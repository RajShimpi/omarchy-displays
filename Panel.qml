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
// the layout survives a restart (scripts/displays-store).
Panel {
  id: root
  moduleName: "techspawn.displays"
  ipcTarget: "techspawn.displays"
  manageIpc: true

  readonly property string configPath: Quickshell.env("HOME") + "/.config/hypr/monitors.lua"
  readonly property string storeScript: Qt.resolvedUrl("scripts/displays-store").toString().replace(/^file:\/\//, "")
  readonly property int confirmSeconds: 15
  readonly property string profilesPath: Quickshell.env("HOME") + "/.config/omarchy/display-profiles.json"
  property var store: Model.parseProfiles("")
  readonly property string setupKey: Model.setupKey(live)
  readonly property var setupProfile: store.profiles[setupKey] || null
  // monitors.lua is only written after the user opts in. A managed block that is
  // already there (earlier versions) counts as opted in until switched off.
  property bool configHasBlock: false
  readonly property bool saveToConfig: store.writeConfig === undefined ? configHasBlock : store.writeConfig === true
  property string pendingStore: ""

  property var live: []          // what Hyprland reports right now
  property var edit: []          // what the panel is showing / editing
  property var snapshot: null    // layout before the last Apply, for revert
  property int countdown: 0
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
    if (!readProc.running) readProc.running = true
  }

  function loaded(raw) {
    var list = Model.parseMonitors(raw)
    if (!list) return
    var keepEdits = dirty && !confirming
    live = list
    if (!keepEdits) edit = Model.clone(list)
    if (!Model.find(edit, selectedName)) {
      var ext = edit.filter(function(m) { return !m.internal && m.enabled })[0]
      selectedName = ext ? ext.name : (edit.length ? edit[0].name : "")
    }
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

  function run(lua) {
    applyProc.command = ["hyprctl", "eval", lua]
    applyProc.running = true
  }

  function apply() {
    if (!dirty || applyProc.running) return
    if (!confirming) snapshot = Model.clone(live)
    run(Model.rules(edit, false).join("\n"))
    countdown = confirmSeconds
    status = ""
  }

  function revert() {
    if (!snapshot) { edit = Model.clone(live); return }
    var back = snapshot
    snapshot = null
    countdown = 0
    edit = Model.clone(back)
    run(Model.rules(back, false).join("\n"))
    status = "Reverted."
  }

  function keep() {
    snapshot = null
    countdown = 0
    saveProfile()
    if (!saveToConfig) {
      status = "Kept. monitors.lua was not changed."
    } else if (!saveProc.running) {
      saveProc.payload = Model.configBlock(live) + "\n"
      saveProc.stdinEnabled = true
      saveProc.running = true
    }
  }

  // ---- profiles (Service.qml applies them on hotplug) ----

  function writeStore(next) {
    store = next
    pendingStore = JSON.stringify(next)
    flushStore()
  }

  // The data goes over stdin: monitor descriptions can carry serial numbers.
  function flushStore() {
    if (pendingStore === "" || profileWriteProc.running) return
    profileWriteProc.payload = pendingStore
    pendingStore = ""
    profileWriteProc.stdinEnabled = true
    profileWriteProc.running = true
  }

  function setSaveToConfig(on) {
    var next = Model.clone(store)
    next.writeConfig = on
    writeStore(next)
    status = on ? "Keep will now also write monitors.lua."
      : "monitors.lua will not be changed. A block already in it stays until you remove it."
  }

  function saveProfile() {
    if (live.length === 0) return
    var next = Model.clone(store)
    next.profiles[setupKey] = Model.profileFrom(live)
    writeStore(next)
  }

  function forgetProfile() {
    var next = Model.clone(store)
    delete next.profiles[setupKey]
    writeStore(next)
    status = "Forgot the layout for this setup."
  }

  function setAutoApply(on) {
    var next = Model.clone(store)
    next.autoApply = on
    writeStore(next)
  }

  function moveCursorTo(m) {
    var lm = Model.find(live, m.name)
    if (!lm || !lm.enabled) return
    var s = Model.logicalSize(lm)
    Quickshell.execDetached(["hyprctl", "dispatch",
      "hl.dsp.cursor.move({ x = " + Math.round(lm.x + s.w / 2) + ", y = " + Math.round(lm.y + s.h / 2) + " })"])
  }

  Component.onCompleted: refresh()
  onOpenedChanged: if (opened) { status = ""; refresh() }

  Process {
    id: readProc
    command: ["hyprctl", "monitors", "all", "-j"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.loaded(text) }
  }

  Process {
    id: applyProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var out = text.trim()
        if (out !== "" && out !== "ok") root.status = out
      }
    }
    onExited: settleTimer.restart()
  }

  FileView {
    path: root.profilesPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.store = Model.parseProfiles(text())
  }

  FileView {
    path: root.configPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.configHasBlock = /^-- >>> techspawn\.displays/m.test(text())
    onLoadFailed: root.configHasBlock = false
  }

  Process {
    id: profileWriteProc
    property string payload: ""
    command: [root.storeScript, "profiles"]
    // Closing stdin after the write tells the script the data is complete.
    onStarted: { write(payload); payload = ""; stdinEnabled = false }
    onExited: function(code) {
      if (code !== 0) root.status = "Couldn't save the layout profile."
      Qt.callLater(root.flushStore)
    }
  }

  Process {
    id: saveProc
    property string payload: ""
    command: [root.storeScript, "save"]
    onStarted: { write(payload); payload = ""; stdinEnabled = false }
    stderr: StdioCollector { id: saveErr; waitForEnd: true }
    onExited: function(code) {
      root.status = code === 0 ? "Saved to ~/.config/hypr/monitors.lua"
        : (saveErr.text.trim() || "Couldn't write " + root.configPath)
    }
  }

  // Hyprland settles the new layout (and may round a scale) a beat after the
  // rule lands; read back what it actually did.
  Timer { id: settleTimer; interval: 300; onTriggered: root.refresh() }

  Timer {
    interval: 1000
    repeat: true
    running: root.confirming
    onTriggered: {
      root.countdown -= 1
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
            onClicked: { root.saveProfile(); root.status = "Saved the layout for this setup." }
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
            ? "Keep these display settings? Reverting in " + root.countdown + " s."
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
            enabled: root.confirming || root.dirty
            opacity: enabled ? 1 : 0.4
            onClicked: root.confirming ? root.keep() : root.apply()
          }
        }
      }
    }
  }
}
