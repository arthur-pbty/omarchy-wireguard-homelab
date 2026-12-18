.pragma library

// Pure helpers, tested by test/run.js under node.

var MAX_CONNS = 32

function str(v, max) { return String(v === undefined || v === null ? "" : v).slice(0, max || 128) }
function strList(v, max) {
  if (!Array.isArray(v)) return []
  return v.slice(0, 16).map(function(s) { return str(s, max || 64) })
}
function num(v) { var n = Number(v); return isFinite(n) && n >= 0 ? n : 0 }

function empty() { return { connections: [], uplink: false, probe: "", reachable: null, latencyMs: null, ok: false } }

// Validates the collector's JSON; anything malformed becomes an empty snapshot.
function parse(text) {
  var j
  try { j = JSON.parse(String(text)) } catch (e) { return empty() }
  if (!j || !Array.isArray(j.connections)) return empty()
  var conns = j.connections.slice(0, MAX_CONNS).map(function(c) {
    return {
      name: str(c.name, 64),
      uuid: validUuid(c.uuid) ? c.uuid : "",
      active: c.active === true,
      device: str(c.device, 32),
      address: strList(c.address),
      dns: strList(c.dns),
      endpoint: str(c.endpoint, 128),
      allowedIps: strList(c.allowedIps),
      autoconnect: c.autoconnect === true,
      rx: num(c.rx),
      tx: num(c.tx)
    }
  }).filter(function(c) { return c.uuid !== "" })
  return {
    connections: conns,
    uplink: j.uplink === true,
    probe: str(j.probe, 128),
    reachable: j.reachable === true ? true : j.reachable === false ? false : null,
    latencyMs: typeof j.latencyMs === "number" && isFinite(j.latencyMs) ? j.latencyMs : null,
    ok: true
  }
}

function validUuid(u) { return typeof u === "string" && /^[0-9a-fA-F-]{36}$/.test(u) }

// The profile the bar acts on: the configured name, else the active one, else the first.
function primary(snap, wanted) {
  var c = snap.connections
  if (c.length === 0) return null
  if (wanted) for (var i = 0; i < c.length; i++) if (c[i].name === wanted) return c[i]
  for (var k = 0; k < c.length; k++) if (c[k].active) return c[k]
  return c[0]
}

// Whether the plugin should bring the tunnel up by itself now.
// opts: { enabled, manualOff, busy, now, lastTry, retryMs }
function shouldAutoConnect(snap, conn, opts) {
  if (!opts.enabled || opts.manualOff || opts.busy || !snap.ok || !snap.uplink) return false
  if (!conn || anyActive(snap)) return false
  return opts.now - opts.lastTry >= opts.retryMs
}

// Whether a tunnel that is up but dead should be restarted now. A WireGuard
// peer resolves its endpoint name only when the profile comes up, so after a
// dynamic-DNS change the tunnel stays "connected" to an old address until it
// is restarted.
// Restarts that do not help back off (x2 each, at most 30 min), so a homelab
// host that is simply down does not bounce the tunnel every minute.
// opts: { afterMs (0 = off), unreachableSince, lastRecover, attempts, busy, now }
function recoverWait(afterMs, attempts) {
  return Math.min(afterMs * Math.pow(2, Math.max(0, attempts || 0)), 30 * 60 * 1000)
}
function shouldRecover(snap, conn, opts) {
  if (!opts.afterMs || opts.busy || !snap.ok || !snap.uplink) return false
  if (!conn || !conn.active || snap.reachable !== false) return false
  if (!opts.unreachableSince || opts.now - opts.unreachableSince < opts.afterMs) return false
  return opts.now - opts.lastRecover >= recoverWait(opts.afterMs, opts.attempts)
}

// Rate history for the sparkline: samples { t, rx, tx } kept for windowMs.
var HISTORY_MAX = 400
function pushHistory(list, sample, windowMs) {
  var out = (list || []).filter(function(p) { return sample.t - p.t <= windowMs })
  out.push(sample)
  return out.length > HISTORY_MAX ? out.slice(out.length - HISTORY_MAX) : out
}
function historyMax(list) {
  var m = 1024   // 1 KB/s floor so an idle tunnel draws flat instead of noise
  for (var i = 0; i < list.length; i++) m = Math.max(m, list[i].rx, list[i].tx)
  return m
}
// Index of the sample closest to time t.
function nearest(list, t) {
  var best = -1, d = Infinity
  for (var i = 0; i < list.length; i++) {
    var e = Math.abs(list[i].t - t)
    if (e < d) { d = e; best = i }
  }
  return best
}

// Validates find-confs.sh output.
function parseConfs(text) {
  var j
  try { j = JSON.parse(String(text)) } catch (e) { return { picker: false, files: [] } }
  var files = Array.isArray(j && j.files) ? j.files : []
  return {
    picker: j.picker === true,
    files: files.slice(0, 10).filter(function(f) {
      return typeof f === "string" && f.length < 512 && /^\/[^\n\0]*\.conf$/.test(f)
    })
  }
}
function baseName(path) { return String(path).replace(/^.*\//, "").replace(/\.conf$/, "") }
function dirName(path, home) {
  var d = String(path).replace(/\/[^\/]*$/, "")
  return home && d.indexOf(home) === 0 ? "~" + d.slice(home.length) : d
}

function anyActive(snap) { return snap.connections.some(function(c) { return c.active }) }

// Bytes per second between two snapshots of the same interface.
function rates(prev, cur, seconds) {
  if (!prev || !cur || seconds <= 0 || prev.uuid !== cur.uuid || !prev.active || !cur.active)
    return { rx: 0, tx: 0 }
  return { rx: Math.max(0, (cur.rx - prev.rx) / seconds), tx: Math.max(0, (cur.tx - prev.tx) / seconds) }
}

function bytes(n) {
  var units = ["B", "KB", "MB", "GB", "TB"]
  var v = num(n), i = 0
  while (v >= 1024 && i < units.length - 1) { v /= 1024; i++ }
  return { value: v, unit: units[i], decimals: i === 0 || v >= 100 ? 0 : 1 }
}

function duration(seconds) {
  var s = Math.max(0, Math.floor(seconds))
  return { hours: Math.floor(s / 3600), minutes: Math.floor((s % 3600) / 60), seconds: s % 60 }
}

if (typeof module !== "undefined") module.exports = { parse: parse, shouldAutoConnect: shouldAutoConnect, shouldRecover: shouldRecover, recoverWait: recoverWait, pushHistory: pushHistory, historyMax: historyMax, nearest: nearest, parseConfs: parseConfs, baseName: baseName, dirName: dirName, primary: primary, anyActive: anyActive, rates: rates, bytes: bytes, duration: duration, validUuid: validUuid }
