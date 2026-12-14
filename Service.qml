import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "Model.js" as Model

// Auto display profiles: when a screen is plugged in or out, look up the
// layout saved for exactly this set of screens and apply it. Runs once per
// shell (a service), unlike the bar widget which exists on every bar.
Item {
  id: root

  readonly property string storeScript: Qt.resolvedUrl("scripts/displays-store").toString().replace(/^file:\/\//, "")
  property int attempts: 0
  // A panel that shows a layout waiting for Keep or Revert holds a marker
  // (displays-store preview). While it does, nothing is applied from here:
  // the hotplug is looked at again every 2 s, `waits` times at most. A marker
  // counts for 60 s at most, so a panel that is gone does not stop this for good.
  property int waits: 0
  readonly property string serviceId: "auto" + Math.random().toString(36).slice(2, 12)
  // The layout to apply once this service holds the marker itself. Its marker
  // counts for 20 s from when it was asked for: the layout is sent within 10 s
  // of that or not at all, and hyprctl eval is over, or killed, 8 s later.
  property string wanted: ""
  property double markAsked: 0
  property bool notified: false
  // The read under way started before the screens changed again: its answer
  // describes the old set and is thrown away.
  property bool staleRead: false

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var n = String(event.name)
      if (n.indexOf("monitoradded") === 0 || n.indexOf("monitorremoved") === 0) root.screensChanged()
    }
  }

  function screensChanged() {
    attempts = 0
    waits = 0
    wanted = ""
    notified = false
    staleRead = readProc.running
    if (!tightenProc.running) tightenProc.running = true
    // Let Hyprland and Omarchy's own monitor watcher settle first.
    settle.interval = 1500
    settle.restart()
  }

  Timer {
    id: settle
    onTriggered: {
      if (readProc.running || applyProc.running || markProc.running) restart()
      else readProc.running = true
    }
  }

  // The screens and the saved layouts as they are now, in one answer from the
  // helper, which bounds what it reads and what it prints.
  Process {
    id: readProc
    command: [root.storeScript, "read"]
    stdout: CappedText { id: readOut }
    onStarted: readOut.reset()
    onExited: function(code) {
      if (root.staleRead) root.staleRead = false
      else if (code === 0 && !readOut.overflow) root.check(readOut.text)
    }
  }

  // Takes the marker, or is refused because a panel holds it. Only with the
  // marker in hand is the layout sent, so a preview and this never overlap.
  Process {
    id: markProc
    command: [root.storeScript, "preview"]
    onStarted: { write(JSON.stringify({ id: root.serviceId, auto: true })); stdinEnabled = false }
    onExited: function(code) {
      var lua = root.wanted
      root.wanted = ""
      if (code !== 0) {
        root.later()
      } else if (lua !== "" && Date.now() - root.markAsked < 10000) {
        applyProc.command = ["timeout", "--kill-after=2", "6", "hyprctl", "eval", lua]
        applyProc.running = true
      } else {
        // The screens changed again meanwhile, or this took too long: nothing is sent.
        root.unmark()
        if (lua !== "") root.later()
      }
    }
  }

  // Gives the marker back; one that stays counts for 20 s at most.
  Process {
    id: unmarkProc
    command: [root.storeScript, "preview-end"]
    onStarted: { write(JSON.stringify({ id: root.serviceId })); stdinEnabled = false }
  }

  function unmark() {
    if (unmarkProc.running) return
    unmarkProc.stdinEnabled = true
    unmarkProc.running = true
  }

  function later() {
    if (++waits <= 40) { settle.interval = 2000; settle.restart() }
  }

  Process {
    id: applyProc
    stdout: CappedText { id: applyOut; limit: 4096 }
    onStarted: applyOut.reset()
    onExited: function(code) {
      root.unmark()
      var output = applyOut.text.trim()
      // Only a layout that Hyprland took is announced, and only once per hotplug.
      if (code === 0 && !applyOut.overflow && (output === "" || output === "ok") && !root.notified) {
        root.notified = true
        // Fixed text: monitor names stay out of process arguments and markup.
        Quickshell.execDetached(["timeout", "--kill-after=2", "5", "omarchy-notification-send", "-g", "󰍺", "Display layout applied", "Restored the saved layout for these screens"])
      }
      // Check once more: a late hotplug handler may still move a screen.
      if (++root.attempts < 2) { settle.interval = 2500; settle.restart() }
    }
  }

  // Make files left by earlier versions private, on start and on every hotplug.
  Process { id: tightenProc; command: [root.storeScript, "tighten"]; running: true }

  // None of these should take long, and each ends itself: the helper after 8 s,
  // hyprctl through timeout. One still there after 10 s is stopped rather than waited on.
  Timer { interval: 10000; running: readProc.running; onTriggered: readProc.running = false }
  Timer { interval: 10000; running: applyProc.running; onTriggered: applyProc.running = false }
  Timer { interval: 10000; running: tightenProc.running; onTriggered: tightenProc.running = false }
  Timer { interval: 10000; running: markProc.running; onTriggered: markProc.running = false }
  Timer { interval: 10000; running: unmarkProc.running; onTriggered: unmarkProc.running = false }

  function check(raw) {
    var got = Model.parseRead(raw)
    if (!got || !got.store.autoApply) return
    // The marker is held: a preview waits for Keep or Revert. Not now.
    if (got.preview) {
      later()
      return
    }
    var live = got.monitors
    if (live.length === 0) return
    var want = Model.withProfile(live, Model.profileFor(got.store, Model.setupKey(live)))
    if (!want || Model.layoutKey(want) === Model.layoutKey(live)) return
    // Asked again right before the eval, and this time for good: the helper
    // hands the marker to one holder at a time, under its lock.
    wanted = Model.rules(want, false).join("\n")
    markAsked = Date.now()
    markProc.stdinEnabled = true
    markProc.running = true
  }
}
