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

  readonly property string profilesPath: Quickshell.env("HOME") + "/.config/omarchy/display-profiles.json"
  readonly property string storeScript: Qt.resolvedUrl("scripts/displays-store").toString().replace(/^file:\/\//, "")
  property var store: Model.parseProfiles("")
  property int attempts: 0

  FileView {
    path: root.profilesPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.store = Model.parseProfiles(text())
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var n = String(event.name)
      if (n.indexOf("monitoradded") === 0 || n.indexOf("monitorremoved") === 0) {
        root.attempts = 0
        if (!tightenProc.running) tightenProc.running = true
        // Let Hyprland and Omarchy's own monitor watcher settle first.
        settle.interval = 1500
        settle.restart()
      }
    }
  }

  Timer { id: settle; onTriggered: if (!readProc.running) readProc.running = true }

  Process {
    id: readProc
    command: ["hyprctl", "monitors", "all", "-j"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.check(text) }
  }

  Process { id: applyProc }

  // Make files left by earlier versions private, on start and on every hotplug.
  Process { id: tightenProc; command: [root.storeScript, "tighten"]; running: true }

  function check(raw) {
    if (!store.autoApply) return
    var live = Model.parseMonitors(raw)
    if (!live || live.length === 0) return
    var profile = store.profiles[Model.setupKey(live)]
    var want = Model.withProfile(live, profile)
    if (!want || Model.layoutKey(want) === Model.layoutKey(live)) return
    applyProc.command = ["hyprctl", "eval", Model.rules(want, false).join("\n")]
    applyProc.running = true
    if (attempts === 0)
      // Fixed text: monitor names stay out of process arguments and markup.
      Quickshell.execDetached(["omarchy-notification-send", "-g", "󰍺", "Display layout applied", "Restored the saved layout for these screens"])
    // Check once more: a late hotplug handler may still move a screen.
    if (++attempts < 2) { settle.interval = 2500; settle.restart() }
  }
}
