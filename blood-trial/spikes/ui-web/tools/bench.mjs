// Compile time and per-frame cost of the module alone, in node: node tools/bench.mjs
import { readFileSync } from 'node:fs'
import { openWindow } from '../site/window.js'
const bytes = readFileSync(new URL('../site/surface.wasm', import.meta.url))
let t = performance.now(); new WebAssembly.Module(bytes); console.log('compile ms', (performance.now() - t).toFixed(1))
t = performance.now(); const ui = await openWindow(bytes, 1100, 760, false); console.log('instantiate + open ms', (performance.now() - t).toFixed(1))
const e = ui.exports
const reply = rows => new TextEncoder().encode(JSON.stringify({ accounts: [{ id: 1, name: 'A', opening: 0, transactions: Array.from({ length: rows }, (_, i) => ({ id: i, date: '2026-12-01', name: 'Row ' + i, cents: i })) }] }))
let now = 1
for (const rows of [60, 200, 1000, 5000]) {
  const body = reply(rows), at = e.blood_alloc(body.length, 16) >>> 0
  new Uint8Array(e.memory.buffer, at, body.length).set(body)
  t = performance.now(); e.deliver_reply(ui.handle, 200, at, body.length); const load = performance.now() - t
  e.blood_free(at, body.length)
  let f; for (let i = 0; i < 60; i++) f = ui.step(now += 16)
  const time = (n, fn) => { const s = performance.now(); for (let i = 0; i < n; i++) f = fn(i); return ((performance.now() - s) / n).toFixed(3) }
  const hover = time(200, i => ui.step(now += 16, 3, 0, 16 * 500, 16 * (320 + i)))
  const rebuild = time(50, i => ui.step(now += 16, 2, 0, 16 * (1000 + i % 2), 16 * 760))
  console.log(`rows ${rows}: decode JSON ${load.toFixed(2)} ms, hover frame ${hover} ms, full redraw ${rebuild} ms, strokes ${f.strokeCount}, text runs ${f.runs.length}, wasm memory ${(f.memoryBytes / 1048576).toFixed(1)} MB`)
}
