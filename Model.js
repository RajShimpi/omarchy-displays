.pragma library

// Pure display-layout logic for the Displays panel: parse what
// `displays-store read` reports, compute the logical layout, snap dragged
// displays onto a shared edge (that shared edge is what the cursor crosses),
// and turn the result into hl.monitor() Lua.

// The same limits as scripts/displays-store, checked again before anything is kept.
var MAX_SCREENS = 16
var MAX_MODES = 256
var MAX_PROFILES = 64

var SCALES = [1, 1.25, 1.5, 1.6, 1.75, 2]
var ROTATIONS = [
  { value: "0", label: "Normal" },
  { value: "1", label: "90°" },
  { value: "2", label: "180°" },
  { value: "3", label: "270°" }
]

function isInternal(name) {
  return /^(eDP|LVDS|DSI)-/.test(String(name))
}

function round2(n) {
  return Math.round(Number(n) * 100) / 100
}

function parseModes(list) {
  var out = []
  var seen = {}
  if (!Array.isArray(list)) return out
  for (var i = 0; i < list.length && i < MAX_MODES; i++) {
    var m = /^(\d+)x(\d+)@([\d.]+)Hz$/.exec(String(list[i]))
    if (!m) continue
    var key = m[1] + "x" + m[2] + "@" + Number(m[3]).toFixed(2)
    if (seen[key]) continue
    seen[key] = true
    out.push({ w: Number(m[1]), h: Number(m[2]), r: Number(m[3]), key: key })
  }
  return out
}

// What `displays-store read` printed, or null when it cannot be used:
// { monitors, store: { autoApply, writeConfig, profiles }, block, preview, problem }.
// The text is at most 256 KiB (CappedText), so parsing it is bounded too.
function parseRead(text) {
  var d
  try { d = JSON.parse(text) } catch (e) { return null }
  if (!d || typeof d !== "object") return null
  var monitors = monitorsFrom(d.monitors)
  if (!monitors) return null
  var store = emptyStore()
  var saved = d.profiles
  if (saved && typeof saved === "object" && !Array.isArray(saved) && Object.keys(saved).length <= MAX_PROFILES)
    store.profiles = saved
  store.autoApply = d.autoApply !== false
  if (typeof d.writeConfig === "boolean") store.writeConfig = d.writeConfig
  return {
    monitors: monitors,
    store: store,
    block: d.block === true,
    preview: d.preview === true,
    problem: typeof d.problem === "string" ? d.problem.slice(0, 300) : ""
  }
}

function emptyStore() {
  return { autoApply: true, profiles: {} }
}

function monitorsFrom(list) {
  if (!Array.isArray(list) || list.length > MAX_SCREENS) return null
  var out = []
  for (var i = 0; i < list.length; i++) {
    var m = list[i]
    if (!m || !m.name || /^HEADLESS-|^FALLBACK/.test(m.name)) continue
    out.push({
      name: String(m.name),
      desc: String(m.description || ""),
      label: labelFor(m),
      internal: isInternal(m.name),
      enabled: m.disabled !== true,
      width: Number(m.width) || 0,
      height: Number(m.height) || 0,
      refresh: Number(m.refreshRate) || 60,
      x: Number(m.x) || 0,
      y: Number(m.y) || 0,
      scale: round2(Number(m.scale) > 0 ? Number(m.scale) : 1),
      transform: Number(m.transform) || 0,
      mirror: (m.mirrorOf && m.mirrorOf !== "none") ? String(m.mirrorOf) : "",
      focused: m.focused === true,
      modes: parseModes(m.availableModes)
    })
  }
  // Built-in first, then left-to-right: a stable order for the list and ids.
  out.sort(function(a, b) {
    if (a.internal !== b.internal) return a.internal ? -1 : 1
    return a.x - b.x || a.y - b.y
  })
  return out
}

function labelFor(m) {
  if (isInternal(m.name)) return "Built-in display"
  var make = String(m.make || "").split(/[ ,(]/)[0]
  var model = String(m.model || "")
  var s = (make + " " + model).trim()
  return s !== "" ? s : String(m.name)
}

function clone(v) {
  return JSON.parse(JSON.stringify(v))
}

function find(list, name) {
  for (var i = 0; i < list.length; i++) if (list[i].name === name) return list[i]
  return null
}

// ---- geometry -------------------------------------------------------------

// Size in layout (logical) pixels: mode divided by scale, swapped when rotated.
function logicalSize(m) {
  var w = Math.round(m.width / (m.scale || 1))
  var h = Math.round(m.height / (m.scale || 1))
  return (m.transform % 2 === 1) ? { w: h, h: w } : { w: w, h: h }
}

// Displays that take part in the arrangement (enabled and not a mirror).
function placed(list) {
  return list.filter(function(m) { return m.enabled && m.mirror === "" })
}

function bounds(list) {
  var p = placed(list)
  if (p.length === 0) return { x: 0, y: 0, w: 1, h: 1 }
  var x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity
  for (var i = 0; i < p.length; i++) {
    var s = logicalSize(p[i])
    x0 = Math.min(x0, p[i].x); y0 = Math.min(y0, p[i].y)
    x1 = Math.max(x1, p[i].x + s.w); y1 = Math.max(y1, p[i].y + s.h)
  }
  return { x: x0, y: y0, w: x1 - x0, h: y1 - y0 }
}

function overlaps(a, as, b, bs) {
  return a.x < b.x + bs.w && a.x + as.w > b.x && a.y < b.y + bs.h && a.y + as.h > b.y
}

// Move everything so the top-left of the layout sits at 0,0.
function normalize(list) {
  var b = bounds(list)
  for (var i = 0; i < list.length; i++) {
    if (!list[i].enabled || list[i].mirror !== "") continue
    list[i].x -= b.x
    list[i].y -= b.y
  }
  return list
}

function clampAlong(v, lo, hi) {
  return Math.max(lo, Math.min(hi, v))
}

// Snap display `name`, dropped at (x, y), flush against the nearest edge of
// another display. Along that edge it keeps where it was dropped, pulled to
// start / centre / end when close. Returns a new, normalized list.
function snap(list, name, x, y) {
  var out = clone(list)
  seat(out, name, x, y, null)
  return normalize(out)
}

// In place: move `name` to the free spot touching one of `only` (default:
// every other placed display) closest to (x, y).
function seat(out, name, x, y, only) {
  var me = find(out, name)
  if (!me) return
  var ms = logicalSize(me)
  var others = placed(out).filter(function(o) {
    return o.name !== name && (!only || only.indexOf(o.name) >= 0)
  })
  if (others.length === 0) { me.x = 0; me.y = 0; return }

  var pull = 60
  function align(v, start, end, len) {
    var opts = [start, end - len, start + Math.round((end - start - len) / 2)]
    for (var i = 0; i < opts.length; i++) if (Math.abs(v - opts[i]) <= pull) return opts[i]
    return v
  }

  var best = null
  for (var i = 0; i < others.length; i++) {
    var o = others[i]
    var os = logicalSize(o)
    // Keep at least this much shared edge so the cursor has room to cross.
    var minY = Math.min(100, ms.h / 4, os.h / 4)
    var minX = Math.min(100, ms.w / 4, os.w / 4)
    var alongY = align(clampAlong(y, o.y - ms.h + minY, o.y + os.h - minY), o.y, o.y + os.h, ms.h)
    var alongX = align(clampAlong(x, o.x - ms.w + minX, o.x + os.w - minX), o.x, o.x + os.w, ms.w)
    var cands = [
      { x: o.x + os.w, y: alongY },   // right of o
      { x: o.x - ms.w, y: alongY },   // left of o
      { x: alongX, y: o.y + os.h },   // below o
      { x: alongX, y: o.y - ms.h }    // above o
    ]
    for (var c = 0; c < cands.length; c++) {
      var cand = cands[c]
      var clash = others.some(function(q) { return overlaps(cand, ms, q, logicalSize(q)) })
      if (clash) continue
      var d = Math.hypot(cand.x - x, cand.y - y)
      if (!best || d < best.d) best = { x: cand.x, y: cand.y, d: d }
    }
  }
  if (best) { me.x = Math.round(best.x); me.y = Math.round(best.y) }
}

// Place `name` on one side of `ref`: "left" | "right" | "above" | "below".
function placeBeside(list, name, ref, side) {
  var out = clone(list)
  var me = find(out, name), r = find(out, ref)
  if (!me || !r || name === ref) return out
  var ms = logicalSize(me), rs = logicalSize(r)
  if (side === "left") { me.x = r.x - ms.w; me.y = r.y }
  else if (side === "right") { me.x = r.x + rs.w; me.y = r.y }
  else if (side === "above") { me.x = r.x + Math.round((rs.w - ms.w) / 2); me.y = r.y - ms.h }
  else { me.x = r.x + Math.round((rs.w - ms.w) / 2); me.y = r.y + rs.h }
  // Anything else still in the way is pushed off along the same axis.
  return snapAll(normalize(out), name)
}

// After a display changes size (mode / scale / rotation), re-seat the others
// so nothing overlaps and every display still touches the layout. `anchor`
// stays where it is; the rest are seated one by one against those before them.
function snapAll(list, anchor) {
  var out = clone(list)
  var order = placed(out).map(function(m) { return m.name })
  if (anchor && order.indexOf(anchor) > 0) {
    order.splice(order.indexOf(anchor), 1)
    order.unshift(anchor)
  }
  for (var i = 1; i < order.length; i++) {
    var m = find(out, order[i])
    var ms = logicalSize(m)
    var earlier = order.slice(0, i).map(function(n) { return find(out, n) })
    var touching = earlier.some(function(o) { return touches(m, ms, o, logicalSize(o)) })
    var clash = earlier.some(function(o) { return overlaps(m, ms, o, logicalSize(o)) })
    if (!touching || clash) seat(out, m.name, m.x, m.y, order.slice(0, i))
  }
  return normalize(out)
}

function touches(a, as, b, bs) {
  var vert = (a.x + as.w === b.x || b.x + bs.w === a.x) && a.y < b.y + bs.h && a.y + as.h > b.y
  var horiz = (a.y + as.h === b.y || b.y + bs.h === a.y) && a.x < b.x + bs.w && a.x + as.w > b.x
  return vert || horiz
}

// ---- presets --------------------------------------------------------------

// "join" | "mirror" | "external" | "internal"
function preset(list, kind) {
  var out = clone(list)
  var internal = out.filter(function(m) { return m.internal })[0]
  var externals = out.filter(function(m) { return !m.internal })
  if (!internal || externals.length === 0) return out
  for (var i = 0; i < out.length; i++) {
    var m = out[i]
    m.mirror = ""
    if (kind === "join" || kind === "mirror") m.enabled = true
    else if (kind === "external") m.enabled = !m.internal
    else if (kind === "internal") m.enabled = m.internal
    if (kind === "mirror" && !m.internal) m.mirror = internal.name
  }
  if (kind === "join") {
    var joined = out
    for (var j = 0; j < externals.length; j++)
      joined = placeBeside(joined, externals[j].name, j === 0 ? internal.name : externals[j - 1].name, "right")
    return joined
  }
  return normalize(out)
}

function currentPreset(list) {
  var internal = list.filter(function(m) { return m.internal })[0]
  var externals = list.filter(function(m) { return !m.internal })
  if (!internal || externals.length === 0) return ""
  if (externals.every(function(m) { return m.mirror === internal.name })) return "mirror"
  if (!internal.enabled) return "external"
  if (externals.every(function(m) { return !m.enabled })) return "internal"
  return "join"
}

// ---- modes ----------------------------------------------------------------

function resolutions(m) {
  var seen = {}, out = []
  for (var i = 0; i < m.modes.length; i++) {
    var k = m.modes[i].w + "x" + m.modes[i].h
    if (seen[k]) continue
    seen[k] = true
    out.push({ value: k, label: m.modes[i].w + " × " + m.modes[i].h })
  }
  out.sort(function(a, b) {
    var pa = a.value.split("x"), pb = b.value.split("x")
    return pb[0] * pb[1] - pa[0] * pa[1]
  })
  return out
}

function refreshRates(m, res) {
  var seen = {}, out = []
  for (var i = 0; i < m.modes.length; i++) {
    var md = m.modes[i]
    if (md.w + "x" + md.h !== res) continue
    var k = md.r.toFixed(2)
    if (seen[k]) continue
    seen[k] = true
    out.push({ value: k, label: (Math.abs(md.r - Math.round(md.r)) < 0.05 ? Math.round(md.r) : md.r.toFixed(2)) + " Hz" })
  }
  out.sort(function(a, b) { return Number(b.value) - Number(a.value) })
  return out
}

// ---- Lua ------------------------------------------------------------------

// Monitor names and descriptions come from the screen itself (EDID), so they
// are escaped: control characters (line breaks included) become spaces.
function luaString(s) {
  return '"' + String(s).replace(/[\x00-\x1f\x7f]/g, " ").replace(/\\/g, "\\\\").replace(/"/g, '\\"') + '"'
}

// Anything written into Lua outside a string has to be a plain finite number.
function num(v, fallback) {
  return typeof v === "number" && isFinite(v) ? v : fallback
}

// `byDesc` pins an external rule to the physical screen instead of the socket.
// The built-in screen keeps its connector name: that is how Omarchy's monitor
// watcher finds its rule when it restores the laptop panel.
function rule(m, byDesc) {
  var output = (byDesc && !m.internal && m.desc !== "") ? "desc:" + m.desc : m.name
  if (!m.enabled) return "hl.monitor({ output = " + luaString(output) + ", disabled = true })"
  var scale = round2(num(m.scale, 1))
  var parts = [
    "output = " + luaString(output),
    "mode = " + luaString(m.width + "x" + m.height + "@" + Number(m.refresh).toFixed(2)),
    "position = " + luaString(m.x + "x" + m.y),
    "scale = " + (scale > 0 ? scale : 1)
  ]
  if (num(m.transform, 0)) parts.push("transform = " + Math.round(num(m.transform, 0)))
  if (m.mirror) parts.push("mirror = " + luaString(m.mirror))
  return "hl.monitor({ " + parts.join(", ") + " })"
}

// Enabled displays first so Hyprland never ends up with zero outputs.
function rules(list, byDesc) {
  var on = list.filter(function(m) { return m.enabled })
  var off = list.filter(function(m) { return !m.enabled })
  return on.concat(off).map(function(m) { return rule(m, byDesc) })
}

function configBlock(list) {
  return rules(list, true).join("\n")
}

function summary(list) {
  var n = list.length
  var p = currentPreset(list)
  var mode = p === "mirror" ? "Mirrored" : p === "external" ? "External only" : p === "internal" ? "Built-in only" : n > 1 ? "Extended" : "Single display"
  return n + (n === 1 ? " display" : " displays") + " · " + mode
}

// ---- profiles -------------------------------------------------------------
// A profile is a saved layout for one set of connected screens. Screens are
// known by what they are, not which port they are in: the built-in panel is
// "internal", an external screen is its description.

function identity(m) {
  return m.internal ? "internal" : (m.desc || m.name)
}

function setupKey(list) {
  return list.map(identity).sort().join(" | ")
}

function setupName(list) {
  return list.map(function(m) { return m.internal ? "Laptop" : m.label }).join(" + ")
}

function profileFrom(list) {
  return {
    name: setupName(list),
    saved: new Date().toISOString(),
    monitors: list.map(function(m) {
      var target = m.mirror ? find(list, m.mirror) : null
      return {
        id: identity(m), enabled: m.enabled, width: m.width, height: m.height,
        refresh: m.refresh, x: m.x, y: m.y, scale: m.scale, transform: m.transform,
        mirrorId: target ? identity(target) : ""
      }
    })
  }
}

// The saved layout for a set of screens, or null. The key is built from what
// the screens call themselves, so it is only ever looked up as an own key.
function profileFor(store, key) {
  var all = store && store.profiles
  return all && Object.prototype.hasOwnProperty.call(all, key) ? all[key] : null
}

// The live list with a profile's settings laid over it, or null when the
// profile does not describe exactly these screens.
function withProfile(list, profile) {
  if (!profile || !Array.isArray(profile.monitors) || profile.monitors.length !== list.length) return null
  var out = clone(list)
  // "=" keeps a screen that calls itself "constructor" off the object's built-in members.
  var byId = {}
  out.forEach(function(m) { byId["=" + identity(m)] = m })
  for (var i = 0; i < profile.monitors.length; i++) {
    var p = profile.monitors[i]
    var m = p ? byId["=" + p.id] : null
    if (!m) return null
    // The profile file can be edited by hand: take only values of the right type.
    m.enabled = p.enabled === true
    m.width = num(p.width, m.width); m.height = num(p.height, m.height); m.refresh = num(p.refresh, m.refresh)
    m.x = num(p.x, m.x); m.y = num(p.y, m.y); m.scale = num(p.scale, m.scale); m.transform = num(p.transform, m.transform)
    m.mirror = p.mirrorId && byId["=" + p.mirrorId] ? byId["=" + p.mirrorId].name : ""
  }
  // A profile is applied with nobody watching: never one that leaves every screen dark.
  return placed(out).length > 0 ? out : null
}

function layoutKey(list) {
  return JSON.stringify(list.map(function(m) {
    return [m.name, m.enabled, m.width, m.height, Number(m.refresh).toFixed(2), m.x, m.y, m.scale, m.transform, m.mirror]
  }))
}
