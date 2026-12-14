import QtQuick
import Quickshell.Io

// What a command prints, up to `limit` characters and no further. Past the
// limit nothing is kept and `overflow` says the output cannot be used.
// scripts/displays-store prints ASCII only, so a chunk never ends inside a
// character.
SplitParser {
  property int limit: 262144
  property string text: ""
  property bool overflow: false

  function reset() {
    text = ""
    overflow = false
  }

  splitMarker: ""
  onRead: function(data) {
    if (overflow) return
    if (text.length + data.length > limit) {
      overflow = true
      text = ""
    } else {
      text += data
    }
  }
}
