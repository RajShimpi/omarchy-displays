import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Displays: arrange external monitors like GNOME's Display settings.
// Drag screens to choose which side they sit on (the shared edge is where the
// cursor crosses), pick resolution / refresh / scale / rotation / mirroring,
// then Apply. Changes go live at once and revert after 15 s unless kept.
// Keep saves the layout for this set of screens; with "Save to monitors.lua"
// switched on it also writes a managed block of ~/.config/hypr/monitors.lua so
// the layout survives a restart. This panel opens no file itself: reading and
// writing are runs of scripts/displays-store. What it reports is bounded, and
// a write reads the file again under a lock, so nothing is written from what
// this panel last saw.
Panel {
  id: root
  moduleName: "rajshimpi.displays"
  ipcTarget: "rajshimpi.displays"
  manageIpc: true

  readonly property string storeScript: Qt.resolvedUrl("scripts/displays-store").toString().replace(/^file:\/\//, "")
  readonly property int confirmSeconds: 15
  property var store: Model.emptyStore()
  readonly property string setupKey: Model.setupKey(live)
  readonly property var setupProfile: Model.profileFor(store, setupKey)
  // monitors.lua is only written after the user opts in. A managed block that is
  // already there (earlier versions) counts as opted in until switched off.
  property bool configHasBlock: false
  readonly property bool saveToConfig: store.writeConfig === undefined ? configHasBlock : store.writeConfig === true
  // Runs of the helper waiting their turn: { command, input, done }.
  property var jobs: []
  property bool storeBusy: false
  // A change was written and the read that shows it has not come back yet.
  property bool storeStale: false
  property bool reading: false

  property var live: []          // what Hyprland reports right now
  property var edit: []          // what the panel is showing / editing
  property var snapshot: null    // layout before the last Apply, for revert
  property int countdown: 0
  // False from Apply until Hyprland's answer to it has been read back. Only
  // then is `live` the layout that Keep would save.
  property bool settled: true
  // A read under way started before the last change, so it is done again.
  property bool rereadQueued: false
  // "Save this setup" was clicked: save what a fresh read reports.
  property bool saveRequested: false
  // The layout to run once the hyprctl eval under way has finished.
  property string queuedLua: ""
  // A preview belongs to the screens it was made for and to the layout that
  // Hyprland reported once it had settled. Keep saves exactly that layout;
  // Revert puts the snapshot back only onto those same screens.
  property string previewKey: ""   // Model.setupKey of the screens read at Apply, with the marker held
  property var confirmed: null     // the layout read back after the Apply
  // "apply", "keep" or "revert" was asked for: decided once a fresh read is in.
  property string pending: ""
  // Apply: the layout asked for, and the live layout and screens it was edited against.
  property var draft: null
  property var basis: null
  property string basisKey: ""
  property string revertWhy: ""
  // From Apply until Keep or Revert is done this panel holds a marker, taken
  // and given back through the helper. Service.qml and the panels of other
  // bars see it and send nothing to Hyprland meanwhile. `marking`: being taken.
  readonly property string panelId: Math.random().toString(36).slice(2, 12) + Date.now().toString(36)
  property bool marking: false
  property bool marked: false
  // The marker counts for 60 s from when it was asked for. Nothing is sent to
  // Hyprland later than 40 s after that, so the last eval (two of at most 8 s
  // each, if one has to wait for the other) is over before the marker is.
  property double markAsked: 0
  readonly property int sendWithin: 40000
  readonly property string screensChanged: "The screens changed while you were deciding. Nothing was saved, and the earlier layout was not put back."
  property string selectedName: ""
  property string status: ""

  readonly property bool dirty: JSON.stringify(layoutKey(edit)) !== JSON.stringify(layoutKey(live))
  readonly property bool confirming: snapshot !== null
  readonly property var selected: Model.find(edit, selectedName) || edit[0] || null
  readonly property bool hasInternal: edit.some(function(m) { return m.internal })
  readonly property bool hasExternal: edit.some(function(m) { return !m.internal })
  readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
  readonly property string font: root.bar ? root.bar.fontFamily : Style.font.family

  // Only the fields that become a monitor rule decide whether there is
  // anything to apply.
  function layoutKey(list) {
    return list.map(function(m) {
      return [m.name, m.enabled, m.width, m.height, Number(m.refresh).toFixed(2), m.x, m.y, m.scale, m.transform, m.mirror]
    })
  }

  function refresh() {
    if (readProc.running) {
      rereadQueued = true
      return
    }
    reading = true
    readProc.running = true
  }

  function readDone(raw) {
    reading = false
    if (rereadQueued) {
      rereadQueued = false
      Qt.callLater(refresh)
      return
    }
    storeStale = false
    var ok = loaded(raw)
    // Plugged in or out since Apply: the preview is over, whatever was clicked.
    if (ok && confirming && Model.setupKey(live) !== previewKey) endPreview(screensChanged)
    if (ok && !marking && !applyProc.running && !settleTimer.running && queuedLua === "") {
      if (confirming && !settled) confirmed = Model.clone(live)
      settled = true
    }
    if (pending !== "") decided(ok)
    if (!saveRequested) return
    saveRequested = false
    if (ok) saveProfile("Saved the layout for this setup.")
    else status = "Couldn't read the displays, so nothing was saved."
  }

  // A helper that could not be started never reports an exit.
  function readLost() {
    if (reading && !readProc.running) readDone("")
  }

  function loaded(raw) {
    var got = Model.parseRead(raw)
    if (!got) return false
    var list = got.monitors
    store = got.store
    configHasBlock = got.block
    if (got.problem !== "" && status === "") status = "Saved layouts can't be used: " + got.problem
    var keepEdits = dirty && !confirming
    live = list
    if (!keepEdits) edit = Model.clone(list)
    if (!Model.find(edit, selectedName)) {
      var ext = edit.filter(function(m) { return !m.internal && m.enabled })[0]
      selectedName = ext ? ext.name : (edit.length ? edit[0].name : "")
    }
    return true
  }

  // ---- editing ----

  function update(name, patch) {
    var out = Model.clone(edit)
    var m = Model.find(out, name)
    if (!m) return
    for (var k in patch) m[k] = patch[k]
    edit = Model.snapAll(out, null)
  }

  function setResolution(name, res) {
    var m = Model.find(edit, name)
    var rates = Model.refreshRates(m, res)
    var wh = res.split("x")
    update(name, { width: Number(wh[0]), height: Number(wh[1]), refresh: rates.length ? Number(rates[0].value) : m.refresh })
  }

  function setEnabled(name, on) {
    if (!on && Model.placed(edit).filter(function(m) { return m.name !== name }).length === 0) {
      status = "At least one display has to stay on."
      return
    }
    // Anything mirroring a display that goes dark gets its own spot back.
    var out = Model.clone(edit)
    out.forEach(function(m) { if (!on && m.mirror === name) m.mirror = "" })
    var me = Model.find(out, name)
    me.enabled = on
    if (on) { var b = Model.bounds(out.filter(function(q) { return q.name !== name })); me.x = b.x + b.w; me.y = b.y }
    edit = Model.snapAll(out, null)
  }

  function setMirror(name, target) {
    if (target !== "" && Model.find(edit, target) && Model.find(edit, target).mirror !== "") {
      status = "Can't mirror a display that is itself mirroring."
      return
    }
    update(name, { mirror: target })
  }

  function applyPreset(kind) { edit = Model.preset(edit, kind) }

  function place(side) {
    if (!selected) return
    var ref = Model.placed(edit).filter(function(m) { return m.name !== selected.name })
    var anchor = ref.filter(function(m) { return m.internal })[0] || ref[0]
    if (anchor) edit = Model.placeBeside(edit, selected.name, anchor.name, side)
  }

  function sideOf(m) {
    if (!m) return ""
    var ref = Model.placed(edit).filter(function(o) { return o.name !== m.name })
    var a = ref.filter(function(o) { return o.internal })[0] || ref[0]
    if (!a) return ""
    var ms = Model.logicalSize(m), as = Model.logicalSize(a)
    if (m.x + ms.w === a.x) return "left"
    if (m.x === a.x + as.w) return "right"
    if (m.y + ms.h === a.y) return "above"
    if (m.y === a.y + as.h) return "below"
    return ""
  }

  // ---- apply / confirm / keep ----

  // One hyprctl eval at a time; a layout asked for meanwhile runs next.
  // timeout ends it after 6 s (KILL 2 s later), whatever the timers below do.
  function run(lua) {
    if (applyProc.running) {
      queuedLua = lua
      return
    }
    applyProc.command = ["timeout", "--kill-after=2", "6", "hyprctl", "eval", lua]
    applyProc.running = true
  }

  function ran(ok, output) {
    if (!ok) {
      var why = output !== "" && output !== "ok" ? output.slice(0, 300) : "hyprctl failed"
      // Part of the layout may have landed, so go back instead of offering Keep.
      if (confirming && queuedLua === "")
        Qt.callLater(revert, "Couldn't apply that layout (" + why + "). Went back to the previous one.")
      else if (!confirming)
        status = "Couldn't put the previous layout back: " + why
    }
    if (queuedLua !== "") {
      var lua = queuedLua
      queuedLua = ""
      Qt.callLater(run, lua)
    } else {
      // Nothing more goes to Hyprland from here: the marker is given back.
      if (!confirming) unmark()
      settleTimer.restart()
    }
  }

  // Apply notes what was asked for and what it was edited against, and takes
  // the marker. Only with the marker held are the screens read again, and that
  // reading decides: it gives the screens the preview is bound to and the
  // layout Revert goes back to. Nothing read before the marker is used for either.
  function apply() {
    if (!dirty || applyProc.running || marking || pending !== "") return
    // A layout that was sent is read back first: until then `live` is not what is on screen.
    if (confirming && !settled) return
    var again = confirming   // a preview of this panel is on screen already
    draft = Model.clone(edit)
    basis = Model.clone(live)
    basisKey = Model.setupKey(live)
    status = ""
    marking = true
    markAsked = Date.now()
    enqueue("preview", JSON.stringify({ id: panelId }), "", function() {
      root.marking = false
      root.marked = true
      if (again && !root.confirming) {
        // The preview this Apply was to replace has ended meanwhile.
        root.draft = null
        if (!applyProc.running && root.queuedLua === "") root.unmark()
        return
      }
      // The marker is held. stored() has just asked for a read that begins
      // now, not before; decided() gets its answer and nothing earlier.
      root.pending = "apply"
    }, function(why) {
      // No marker: nothing is sent. A preview already on screen stays as it is.
      root.marking = false
      root.draft = null
      root.status = "Not applied: " + why.replace(/\.$/, "") + "."
    })
  }

  // The read made with the marker held is in (`ok`: it came back). The layout
  // is sent only if the screens are still exactly what the draft was edited
  // against; Service.qml or anything else may have changed them since the click.
  function applyDecided(ok) {
    var wanted = draft
    draft = null
    if (!wanted) return
    var why = ""
    if (!ok)
      why = "Couldn't read the displays just before Apply, so nothing was applied."
    else if (Model.setupKey(live) !== basisKey || Model.layoutKey(live) !== Model.layoutKey(basis))
      why = "The screens changed just before Apply, so nothing was applied. Check the layout and apply again."
    if (why !== "") {
      if (confirming && ok) {
        // Changed under a preview that was waiting for Keep: that preview is over too.
        endPreview(why)
        return
      }
      status = why
      // A preview already on screen goes on under the marker; without one the marker goes back.
      if (confirming) return
      if (ok) edit = Model.clone(live)
      unmark()
      return
    }
    if (!confirming) {
      // From the read just made, never from what the panel held at the click.
      snapshot = Model.clone(live)
      previewKey = Model.setupKey(live)
    }
    settled = false
    confirmed = null
    countdown = confirmSeconds
    revertWhy = ""
    // layoutKey() covers every value a rule is built from (connector, mode,
    // position, scale, transform, mirror), so `wanted` differs from the read
    // just made only by the user's edits.
    run(Model.rules(wanted, false).join("\n"))
  }

  // Keep and Revert are decided on what the screens are when they are asked
  // for, so each reads first; decided() runs when that read is in.
  function revert(why) {
    if (!snapshot) { edit = Model.clone(live); return }
    if (why) revertWhy = why
    if (marking || pending !== "") return
    pending = "revert"
    refresh()
  }

  function keep() {
    if (!confirming || !settled || !confirmed || marking || pending !== "") return
    pending = "keep"
    refresh()
  }

  // `ok`: the read that was waited for came back.
  function decided(ok) {
    var what = pending
    pending = ""
    if (what === "apply") {
      applyDecided(ok)
      return
    }
    if (!confirming) return
    var late = Date.now() - markAsked >= sendWithin
    if (!ok) {
      // Not known what is plugged in now: nothing is saved, nothing is put back.
      // Revert is asked again by the countdown timer, a second from now.
      if (what === "keep") {
        status = "Couldn't read the displays, so nothing was saved."
      } else if (!late) {
        status = "Couldn't read the displays, so the earlier layout is not back yet. Trying again."
        countdown = 0
      } else {
        endPreview("Couldn't read the displays, so the earlier layout was not put back.")
      }
      return
    }
    // The screens this preview was made for, and no others. (readDone() has
    // ended the preview already when they differ; neither relies on the other.)
    if (Model.setupKey(live) !== previewKey) {
      endPreview(screensChanged)
      return
    }
    if (what === "revert" && late) {
      endPreview("Too much time has passed since Apply, so the earlier layout was not put back.")
      return
    }
    // The layout that was read back after Apply, and no other.
    if (what === "keep" && Model.layoutKey(live) !== Model.layoutKey(confirmed)) {
      endPreview("The layout was changed by something else while you were deciding. Nothing was saved.")
      return
    }
    var kept = confirmed, key = previewKey, back = snapshot
    snapshot = null
    confirmed = null
    countdown = 0
    if (what === "keep") {
      // Exactly the layout that was confirmed, under the screens it was made for.
      change({ save: { key: key, profile: Model.profileFrom(kept) } }, saveToConfig ? "" : "Kept. monitors.lua was not changed.")
      if (saveToConfig)
        enqueue("save", Model.configBlock(kept) + "\n", "Saved to ~/.config/hypr/monitors.lua")
      // The marker goes after the save: the service finds the layout already saved.
      unmark()
    } else {
      edit = Model.clone(back)
      run(Model.rules(back, false).join("\n"))
      status = revertWhy || "Reverted."
    }
  }

  // The preview is over without Keep or Revert: nothing is saved and nothing is put back.
  function endPreview(why) {
    snapshot = null
    confirmed = null
    countdown = 0
    pending = ""
    draft = null
    edit = Model.clone(live)
    status = why
    // An eval still under way gives the marker back when it ends, in ran().
    if (!applyProc.running && queuedLua === "") unmark()
  }

  // Gives the marker back. One that is never given back counts for 60 s at most.
  function unmark() {
    if (!marked) return
    marked = false
    enqueue("preview-end", JSON.stringify({ id: panelId }), "", null, function(why) {})
  }

  // ---- saved layouts and monitors.lua (Service.qml applies the layouts on hotplug) ----

  // One run of the helper at a time, in the order asked. The data goes over
  // stdin: monitor descriptions can carry serial numbers. `done` is shown once
  // that run has succeeded, never before; then `then` is called. A run that
  // fails calls `fail` with the reason, or reports it and drops what waits.
  function enqueue(command, input, done, then, fail) {
    jobs = jobs.concat([{ command: command, input: input, done: done, then: then || null, fail: fail || null }])
    runJobs()
  }

  function runJobs() {
    if (jobs.length === 0 || storeBusy || storeProc.running) return
    var job = jobs[0]
    jobs = jobs.slice(1)
    storeBusy = true
    storeProc.job = job
    storeProc.input = job.input
    storeProc.command = [storeScript, job.command]
    storeProc.stdinEnabled = true
    storeProc.running = true
  }

  // `code` is -1 when the helper could not be started at all.
  function stored(code) {
    if (!storeBusy || storeProc.running) return
    storeBusy = false
    var job = storeProc.job
    storeProc.job = null
    // Show what is on disk and on screen now: a read that begins after this
    // run has ended (refresh() throws away one that began earlier and reads
    // again). A `then` below may wait for its answer.
    storeStale = true
    refresh()
    if (code === 0) {
      if (job.done !== "") status = job.done
      if (job.then) job.then()
    } else {
      var why = storeErr.text.trim().split("\n").pop().replace(/^displays-store: /, "").slice(0, 300)
      if (code <= 0 || why === "") why = "the helper script did not run to the end."
      if (job.fail) {
        job.fail(why)
      } else {
        // What is still waiting came from the same click; it is not written on top of a failure.
        // The marker's own runs stay: they change no saved layout.
        jobs = jobs.filter(function(j) { return j.fail !== null })
        status = "Not saved: " + why
      }
    }
    Qt.callLater(runJobs)
  }

  // A change to the saved layouts: the helper lays it over the file as it is on disk.
  function change(patch, done) {
    enqueue("update", JSON.stringify(patch), done)
  }

  function setSaveToConfig(on) {
    change({ writeConfig: on }, on ? "Keep will now also write monitors.lua."
      : "monitors.lua will not be changed. A block already in it stays until you remove it.")
  }

  function saveProfile(done) {
    if (live.length === 0) {
      status = "There is no display to save a layout for."
      return
    }
    change({ save: { key: setupKey, profile: Model.profileFrom(live) } }, done)
  }

  // Saves what Hyprland reports now, not what this panel read when it opened.
  function saveSetup() {
    saveRequested = true
    refresh()
  }

  function forgetProfile() {
    change({ forget: setupKey }, "Forgot the layout for this setup.")
  }

  function setAutoApply(on) {
    change({ autoApply: on }, "")
  }

  function moveCursorTo(m) {
    var lm = Model.find(live, m.name)
    if (!lm || !lm.enabled) return
    var s = Model.logicalSize(lm)
    Quickshell.execDetached(["timeout", "--kill-after=2", "5", "hyprctl", "dispatch",
      "hl.dsp.cursor.move({ x = " + Math.round(lm.x + s.w / 2) + ", y = " + Math.round(lm.y + s.h / 2) + " })"])
  }

  Component.onCompleted: refresh()
  onOpenedChanged: if (opened) { status = ""; refresh() }

  // The screens, the saved layouts and whether monitors.lua holds the block:
  // one answer from the helper, which bounds what it reads and what it prints.
  Process {
    id: readProc
    command: [root.storeScript, "read"]
    stdout: CappedText { id: readOut }
    onStarted: readOut.reset()
    onExited: function(code) { root.readDone(code === 0 && !readOut.overflow ? readOut.text : "") }
    onRunningChanged: if (!running) Qt.callLater(root.readLost)
  }

  Process {
    id: applyProc
    stdout: CappedText { id: applyOut; limit: 4096 }
    onStarted: applyOut.reset()
    onExited: function(code) {
      var output = applyOut.text.trim()
      root.ran(code === 0 && !applyOut.overflow && (output === "" || output === "ok"), output)
    }
  }

  Process {
    id: storeProc
    property string input: ""
    property var job: null
    // Closing stdin after the write tells the script the data is complete.
    onStarted: { storeErr.reset(); write(input); input = ""; stdinEnabled = false }
    stderr: CappedText { id: storeErr; limit: 4096 }
    onExited: function(code) { root.stored(code) }
    // A helper that could not be started never reports an exit.
    onRunningChanged: if (!running) Qt.callLater(root.stored, -1)
  }

  // None of these should take long, and each ends itself: the helper after
  // 8 s, hyprctl through timeout. Should one still be there after 10 s it is
  // stopped, so the panel never waits forever; that is a failure like any other.
  Timer { interval: 10000; running: readProc.running; onTriggered: readProc.running = false }
  Timer { interval: 10000; running: applyProc.running; onTriggered: applyProc.running = false }
  Timer { interval: 10000; running: storeProc.running; onTriggered: storeProc.running = false }

  // Hyprland settles the new layout (and may round a scale) a beat after the
  // rule lands; read back what it actually did.
  Timer { id: settleTimer; interval: 300; onTriggered: root.refresh() }

  Timer {
    interval: 1000
    repeat: true
    running: root.confirming
    onTriggered: {
      if (root.countdown > 0) root.countdown -= 1
      if (root.countdown <= 0) root.revert()
    }
  }

  // Plugging a screen in or out, or a config reload, changes what exists.
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var n = String(event.name)
      if (n.indexOf("monitoradded") === 0 || n.indexOf("monitorremoved") === 0 || n === "configreloaded")
        hotplugTimer.restart()
    }
  }
  Timer { id: hotplugTimer; interval: 500; onTriggered: root.refresh() }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.live.length > 1 ? "󰍺" : "󰍹"
    tooltipText: "Displays"
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(460))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: resDrop.popupOpen || rateDrop.popupOpen || mirrorDrop.popupOpen
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onActivateRequested: root.apply()

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero ----------
        Row {
          width: parent.width
          spacing: Style.space(14)

          Text {
            textFormat: Text.PlainText
            text: "󰍺"
            color: root.fg
            font.family: root.font
            font.pixelSize: Style.font.display
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)
            Text {
              textFormat: Text.PlainText
              text: "Displays"
              color: root.fg
              font.family: root.font
              font.pixelSize: Style.font.title
              font.bold: true
            }
            Text {
              textFormat: Text.PlainText
              text: Model.summary(root.edit).toUpperCase()
              color: Qt.darker(root.fg, 1.4)
              font.family: root.font
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
            }
          }
        }

        // ---------- Display mode presets (like Super+P) ----------
        ButtonGroup {
          visible: root.hasInternal && root.hasExternal
          width: parent.width
          focusable: false
          foreground: root.fg
          fontFamily: root.font
          fontSize: Style.font.bodySmall
          value: Model.currentPreset(root.edit)
          options: [
            { value: "join", label: "Join" },
            { value: "mirror", label: "Mirror" },
            { value: "external", label: "External only" },
            { value: "internal", label: "Built-in only" }
          ]
          onChanged: function(v) { root.applyPreset(v) }
        }

        // ---------- Arrangement ----------
        Rectangle {
          id: stage
          width: parent.width
          height: Style.space(190)
          radius: Style.cornerRadius
          color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.05)
          border.width: 1
          border.color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.12)

          readonly property var box: Model.bounds(root.edit)
          readonly property real pad: Style.space(22)
          readonly property real k: Math.min((width - pad * 2) / Math.max(1, box.w), (height - pad * 2) / Math.max(1, box.h))
          readonly property real ox: (width - box.w * k) / 2
          readonly property real oy: (height - box.h * k) / 2

          Repeater {
            model: Model.placed(root.edit)

            delegate: Rectangle {
              id: tile
              required property var modelData
              required property int index
              readonly property var sz: Model.logicalSize(modelData)
              readonly property bool isSel: root.selected && root.selected.name === modelData.name
              readonly property var mirrors: root.edit.filter(function(o) { return o.mirror === modelData.name })
              property real dx: 0
              property real dy: 0

              x: stage.ox + (modelData.x - stage.box.x) * stage.k + dx
              y: stage.oy + (modelData.y - stage.box.y) * stage.k + dy
              width: Math.max(8, sz.w * stage.k - 2)
              height: Math.max(8, sz.h * stage.k - 2)
              z: drag.pressed ? 10 : (isSel ? 2 : 1)
              radius: Math.max(2, Style.cornerRadius / 2)
              color: isSel ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.28) : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.14)
              border.width: isSel ? 2 : 1
              border.color: isSel ? Commons.Color.accent : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.35)

              Behavior on x { enabled: !drag.pressed; NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
              Behavior on y { enabled: !drag.pressed; NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

              Column {
                anchors.centerIn: parent
                width: parent.width - Style.space(8)
                spacing: 1
                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  horizontalAlignment: Text.AlignHCenter
                  text: (tile.modelData.internal ? "󰌢 " : "󰍹 ") + tile.modelData.name
                  color: root.fg
                  font.family: root.font
                  font.pixelSize: Style.font.bodySmall
                  font.bold: true
                  elide: Text.ElideRight
                }
                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  horizontalAlignment: Text.AlignHCenter
                  text: tile.modelData.width + "×" + tile.modelData.height
                    + (tile.mirrors.length ? "  ·  mirrored" : "")
                  color: Qt.darker(root.fg, 1.4)
                  font.family: root.font
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }
              }

              MouseArea {
                id: drag
                anchors.fill: parent
                cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                property point start
                onPressed: function(e) {
                  root.selectedName = tile.modelData.name
                  start = mapToItem(stage, e.x, e.y)
                }
                onPositionChanged: function(e) {
                  var p = mapToItem(stage, e.x, e.y)
                  tile.dx = p.x - start.x
                  tile.dy = p.y - start.y
                }
                onReleased: {
                  if (Math.abs(tile.dx) + Math.abs(tile.dy) > 4) {
                    var nx = tile.modelData.x + tile.dx / stage.k
                    var ny = tile.modelData.y + tile.dy / stage.k
                    tile.dx = 0; tile.dy = 0
                    root.edit = Model.snap(root.edit, tile.modelData.name, Math.round(nx), Math.round(ny))
                  } else {
                    tile.dx = 0; tile.dy = 0
                  }
                }
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottomMargin: Style.space(4)
            text: "Drag to arrange · the cursor crosses where screens touch"
            color: Qt.darker(root.fg, 1.8)
            font.family: root.font
            font.pixelSize: Style.font.caption
          }
        }

        // ---------- Quick side placement ----------
        Column {
          visible: root.selected && root.selected.enabled && root.selected.mirror === "" && Model.placed(root.edit).length > 1
          width: parent.width
          spacing: Style.space(8)

          PanelSectionHeader {
            text: root.selected ? (root.selected.name + " SITS ON THE") : ""
            foreground: root.fg
            fontFamily: root.font
          }

          ButtonGroup {
            width: parent.width
            focusable: false
            foreground: root.fg
            fontFamily: root.font
            fontSize: Style.font.bodySmall
            value: root.sideOf(root.selected)
            options: [
              { value: "left", label: "󰁍 Left", tooltip: "Left of the other display" },
              { value: "right", label: "Right 󰁔", tooltip: "Right of the other display" },
              { value: "above", label: "󰁝 Above", tooltip: "Above the other display" },
              { value: "below", label: "󰁅 Below", tooltip: "Below the other display" }
            ]
            onChanged: function(v) { root.place(v) }
          }
        }

        PanelSeparator { foreground: root.fg }

        // ---------- Selected display ----------
        Column {
          visible: root.selected !== null
          width: parent.width
          spacing: Style.space(10)

          Item {
            width: parent.width
            implicitHeight: Math.max(selTitle.implicitHeight, onSwitch.implicitHeight)

            Column {
              id: selTitle
              anchors.left: parent.left
              anchors.right: onSwitch.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: root.selected ? root.selected.label : ""
                color: root.fg
                font.family: root.font
                font.pixelSize: Style.font.body
                font.bold: true
                elide: Text.ElideRight
              }
              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: root.selected ? root.selected.name + (root.selected.desc ? "  ·  " + root.selected.desc : "") : ""
                color: Qt.darker(root.fg, 1.5)
                font.family: root.font
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
                // A description with line breaks in it stays one line.
                maximumLineCount: 1
              }
            }

            ToggleSwitch {
              id: onSwitch
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              foreground: root.fg
              checked: root.selected ? root.selected.enabled : false
              onToggled: root.setEnabled(root.selected.name, !root.selected.enabled)
            }
          }

          Row {
            visible: root.selected && root.selected.enabled
            width: parent.width
            spacing: Style.space(10)

            Dropdown {
              id: resDrop
              width: (parent.width - parent.spacing) * 0.58
              label: "RESOLUTION"
              foreground: root.fg
              fontFamily: root.font
              value: root.selected ? root.selected.width + "x" + root.selected.height : ""
              options: root.selected ? Model.resolutions(root.selected) : []
              onChanged: function(v) { root.setResolution(root.selected.name, v) }
            }

            Dropdown {
              id: rateDrop
              width: (parent.width - parent.spacing) * 0.42
              label: "REFRESH RATE"
              foreground: root.fg
              fontFamily: root.font
              value: root.selected ? Number(root.selected.refresh).toFixed(2) : ""
              options: root.selected ? Model.refreshRates(root.selected, root.selected.width + "x" + root.selected.height) : []
              onChanged: function(v) { root.update(root.selected.name, { refresh: Number(v) }) }
            }
          }

          Column {
            visible: root.selected && root.selected.enabled
            width: parent.width
            spacing: Style.space(6)
            PanelSectionHeader { text: "SCALE"; foreground: root.fg; fontFamily: root.font }
            ButtonGroup {
              width: parent.width
              focusable: false
              foreground: root.fg
              fontFamily: root.font
              fontSize: Style.font.bodySmall
              value: root.selected ? String(root.selected.scale) : ""
              options: Model.SCALES.map(function(s) { return { value: String(s), label: Math.round(s * 100) + "%" } })
              onChanged: function(v) { root.update(root.selected.name, { scale: Number(v) }) }
            }
          }

          Column {
            visible: root.selected && root.selected.enabled
            width: parent.width
            spacing: Style.space(6)
            PanelSectionHeader { text: "ROTATION"; foreground: root.fg; fontFamily: root.font }
            ButtonGroup {
              width: parent.width
              focusable: false
              foreground: root.fg
              fontFamily: root.font
              fontSize: Style.font.bodySmall
              value: root.selected ? String(root.selected.transform % 4) : "0"
              options: Model.ROTATIONS
              onChanged: function(v) { root.update(root.selected.name, { transform: Number(v) }) }
            }
          }

          Row {
            visible: root.selected && root.selected.enabled && root.edit.length > 1
            width: parent.width
            spacing: Style.space(10)

            Dropdown {
              id: mirrorDrop
              width: (parent.width - parent.spacing) * 0.58
              label: "MIRROR"
              foreground: root.fg
              fontFamily: root.font
              value: root.selected ? root.selected.mirror : ""
              options: {
                if (!root.selected) return []
                var opts = [{ value: "", label: "Off (extend)" }]
                root.edit.forEach(function(m) {
                  if (m.name !== root.selected.name && m.enabled) opts.push({ value: m.name, label: "Show " + m.name })
                })
                return opts
              }
              onChanged: function(v) { root.setMirror(root.selected.name, v) }
            }

            Button {
              width: (parent.width - parent.spacing) * 0.42
              anchors.bottom: mirrorDrop.bottom
              height: Style.spacing.controlHeight
              iconText: "󰇀"
              text: "Move cursor here"
              fontSize: Style.font.bodySmall
              foreground: root.fg
              fontFamily: root.font
              bordered: true
              tooltipText: "Warp the pointer to the middle of this display"
              onClicked: root.moveCursorTo(root.selected)
            }
          }
        }

        // ---------- Saved layouts ----------
        PanelSeparator { foreground: root.fg }

        Item {
          width: parent.width
          implicitHeight: Math.max(profInfo.implicitHeight, autoSwitch.implicitHeight)

          Column {
            id: profInfo
            anchors.left: parent.left
            anchors.right: autoSwitch.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)
            Text {
              textFormat: Text.PlainText
              text: "Auto-apply saved layouts"
              color: root.fg
              font.family: root.font
              font.pixelSize: Style.font.body
              font.bold: true
            }
            Text {
              textFormat: Text.PlainText
              width: parent.width
              wrapMode: Text.Wrap
              text: (root.setupProfile
                ? "This setup is remembered (" + root.setupProfile.name + ")."
                : "This setup isn't saved yet. Apply + Keep, or Save now.")
                + "  " + Object.keys(root.store.profiles).length + " saved in total."
              color: Qt.darker(root.fg, 1.5)
              font.family: root.font
              font.pixelSize: Style.font.caption
            }
          }

          ToggleSwitch {
            id: autoSwitch
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            foreground: root.fg
            checked: root.store.autoApply !== false
            // The switch shows what is on disk; it moves once the change is written.
            busy: root.storeBusy || root.jobs.length > 0 || root.storeStale
            onToggled: root.setAutoApply(!(root.store.autoApply !== false))
          }
        }

        Row {
          width: parent.width
          spacing: Style.space(8)
          readonly property real cell: (width - spacing) / 2

          Button {
            width: parent.cell
            text: root.setupProfile ? "Update saved layout" : "Save this setup"
            iconText: "󰆓"
            fontSize: Style.font.bodySmall
            foreground: root.fg
            fontFamily: root.font
            bordered: true
            tooltipText: "Remember the current (applied) layout for this set of screens"
            onClicked: root.saveSetup()
          }

          Button {
            width: parent.cell
            text: "Forget this setup"
            iconText: "󰆴"
            fontSize: Style.font.bodySmall
            foreground: root.fg
            fontFamily: root.font
            bordered: true
            enabled: root.setupProfile !== null
            opacity: enabled ? 1 : 0.4
            onClicked: root.forgetProfile()
          }
        }

        Item {
          width: parent.width
          implicitHeight: Math.max(configInfo.implicitHeight, configSwitch.implicitHeight)

          Column {
            id: configInfo
            anchors.left: parent.left
            anchors.right: configSwitch.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)
            Text {
              textFormat: Text.PlainText
              text: "Save to monitors.lua"
              color: root.fg
              font.family: root.font
              font.pixelSize: Style.font.body
              font.bold: true
            }
            Text {
              textFormat: Text.PlainText
              width: parent.width
              wrapMode: Text.Wrap
              text: "When on, Keep changes also writes a marked block in ~/.config/hypr/monitors.lua (with a backup), so the layout survives a restart."
              color: Qt.darker(root.fg, 1.5)
              font.family: root.font
              font.pixelSize: Style.font.caption
            }
          }

          ToggleSwitch {
            id: configSwitch
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            foreground: root.fg
            checked: root.saveToConfig
            busy: root.storeBusy || root.jobs.length > 0 || root.storeStale
            onToggled: root.setSaveToConfig(!root.saveToConfig)
          }
        }

        // ---------- Status + actions ----------
        Text {
          textFormat: Text.PlainText
          visible: text !== ""
          width: parent.width
          wrapMode: Text.Wrap
          text: root.confirming
            ? (root.status !== "" ? root.status + " " : "") + "Keep these display settings? Reverting in " + root.countdown + " s."
            : root.status
          color: root.confirming ? Commons.Color.accent : Qt.darker(root.fg, 1.3)
          font.family: root.font
          font.pixelSize: Style.font.bodySmall
          font.bold: root.confirming
        }

        Row {
          width: parent.width
          spacing: Style.space(8)
          readonly property real cell: (width - spacing) / 2

          Button {
            width: parent.cell
            text: root.confirming ? "Revert" : "Reset"
            iconText: "󰕌"
            fontSize: Style.font.bodySmall
            foreground: root.fg
            fontFamily: root.font
            bordered: true
            enabled: root.confirming || root.dirty
            opacity: enabled ? 1 : 0.4
            onClicked: root.confirming ? root.revert() : (root.edit = Model.clone(root.live))
          }

          Button {
            width: parent.cell
            text: root.confirming ? "Keep changes" : "Apply"
            iconText: root.confirming ? "󰄬" : "󰐊"
            fontSize: Style.font.bodySmall
            foreground: root.fg
            fontFamily: root.font
            bordered: true
            active: root.confirming || root.dirty
            // Keep waits until the applied layout has been read back.
            enabled: root.confirming ? root.settled : root.dirty
            opacity: enabled ? 1 : 0.4
            onClicked: root.confirming ? root.keep() : root.apply()
          }
        }
      }
    }
  }
}
