// node test/run.js — parser and helper checks (Wg.js without its QML pragma)
const fs = require("fs"), path = require("path"), assert = require("assert")
const src = fs.readFileSync(path.join(__dirname, "..", "Wg.js"), "utf8").replace(/^\.pragma library/m, "")
const m = { exports: {} }; new Function("module", src)(m); const Wg = m.exports
const load = f => Wg.parse(fs.readFileSync(path.join(__dirname, f), "utf8"))

const up = load("connected.json")
assert.ok(up.ok); assert.strictEqual(up.connections.length, 2)
assert.strictEqual(Wg.primary(up, "").active, true)
assert.strictEqual(up.reachable, true)
assert.strictEqual(Wg.anyActive(load("disconnected.json")), false)
assert.strictEqual(load("degraded.json").reachable, false)

// Garbage and hostile input
assert.strictEqual(Wg.parse("not json").ok, false)
assert.strictEqual(Wg.parse('{"connections":"x"}').ok, false)
const evil = Wg.parse(JSON.stringify({ connections: [
  { name: "<img src=x>".repeat(50), uuid: "../../etc; rm -rf /", active: true },
  { name: "ok", uuid: "00000000-0000-4000-8000-000000000001", active: "yes", rx: -5, tx: "1e3" }
], reachable: "maybe", latencyMs: "12" }))
assert.strictEqual(evil.connections.length, 1, "invalid uuid dropped")
assert.strictEqual(evil.connections[0].active, false, "only boolean true counts")
assert.strictEqual(evil.connections[0].rx, 0)
assert.strictEqual(evil.reachable, null); assert.strictEqual(evil.latencyMs, null)
assert.ok(Wg.parse(JSON.stringify({ connections: [{ name: "x".repeat(500), uuid: "00000000-0000-4000-8000-000000000001" }] })).connections[0].name.length <= 64)

// Primary selection
const two = { connections: [
  { name: "a", uuid: "1", active: false }, { name: "b", uuid: "2", active: true } ] }
assert.strictEqual(Wg.primary(two, "").name, "b")
assert.strictEqual(Wg.primary(two, "a").name, "a")
assert.strictEqual(Wg.primary({ connections: [] }, ""), null)

// Rates and units
assert.deepStrictEqual(Wg.rates({ uuid: "1", active: true, rx: 0, tx: 0 }, { uuid: "1", active: true, rx: 2048, tx: 1024 }, 2), { rx: 1024, tx: 512 })
assert.deepStrictEqual(Wg.rates(null, { uuid: "1", active: true, rx: 5, tx: 5 }, 2), { rx: 0, tx: 0 })
assert.deepStrictEqual(Wg.bytes(1536), { value: 1.5, unit: "KB", decimals: 1 })
assert.deepStrictEqual(Wg.duration(3725), { hours: 1, minutes: 2, seconds: 5 })
// Auto-connect
const down = load("disconnected.json"); down.uplink = true
const o = { enabled: true, manualOff: false, busy: false, now: 100000, lastTry: 0, retryMs: 30000 }
const c = Wg.primary(down, "")
assert.strictEqual(Wg.shouldAutoConnect(down, c, o), true)
assert.strictEqual(Wg.shouldAutoConnect(down, c, { ...o, manualOff: true }), false, "respects manual disconnect")
assert.strictEqual(Wg.shouldAutoConnect(down, c, { ...o, enabled: false }), false)
assert.strictEqual(Wg.shouldAutoConnect(down, c, { ...o, lastTry: 90000 }), false, "backs off after a try")
assert.strictEqual(Wg.shouldAutoConnect({ ...down, uplink: false }, c, o), false, "waits for wifi/ethernet")
assert.strictEqual(Wg.shouldAutoConnect(load("connected.json"), c, o), false, "already up")
assert.strictEqual(Wg.parse('{"connections":[],"uplink":"yes"}').uplink, false)
// Dead tunnel recovery
const dead = load("degraded.json"); const dc = Wg.primary(dead, "")
const r = { afterMs: 90000, unreachableSince: 10000, lastRecover: 0, busy: false, now: 100000 }
assert.strictEqual(Wg.shouldRecover(dead, dc, r), true)
assert.strictEqual(Wg.shouldRecover(dead, dc, { ...r, now: 50000 }), false, "not unreachable long enough")
assert.strictEqual(Wg.shouldRecover(dead, dc, { ...r, afterMs: 0 }), false, "disabled")
assert.strictEqual(Wg.shouldRecover(dead, dc, { ...r, lastRecover: 60000 }), false, "one restart per window")
assert.strictEqual(Wg.shouldRecover(dead, dc, { ...r, now: 300000, lastRecover: 100000, attempts: 1 }), true, "second try after 2x")
assert.strictEqual(Wg.shouldRecover(dead, dc, { ...r, now: 300000, lastRecover: 100000, attempts: 2 }), false, "third try waits 4x")
assert.strictEqual(Wg.recoverWait(90000, 20), 1800000, "capped at 30 min")
assert.strictEqual(Wg.shouldRecover({ ...dead, uplink: false }, dc, r), false, "no network: nothing to recover")
assert.strictEqual(Wg.shouldRecover(up, Wg.primary(up, ""), r), false, "healthy")

// History
let h = []
for (let t = 0; t <= 400000; t += 10000) h = Wg.pushHistory(h, { t, rx: t, tx: 1 }, 300000)
assert.strictEqual(h[0].t, 100000); assert.strictEqual(h[h.length - 1].t, 400000)
assert.strictEqual(Wg.historyMax(h), 400000); assert.strictEqual(Wg.historyMax([]), 1024)
assert.strictEqual(h[Wg.nearest(h, 204000)].t, 200000)

// Import list
const cf = Wg.parseConfs(JSON.stringify({ picker: true, files: ["/home/u/Downloads/wg0.conf", "relative.conf", "/x/y.txt", "/a/b\nc.conf", 5] }))
assert.deepStrictEqual(cf, { picker: true, files: ["/home/u/Downloads/wg0.conf"] })
assert.deepStrictEqual(Wg.parseConfs("nope"), { picker: false, files: [] })
assert.strictEqual(Wg.baseName("/home/u/Downloads/wg0.conf"), "wg0")
assert.strictEqual(Wg.dirName("/home/u/Downloads/wg0.conf", "/home/u"), "~/Downloads")
console.log("ok")
