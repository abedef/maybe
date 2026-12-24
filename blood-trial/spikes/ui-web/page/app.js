// Starts Blood's browser host and adds the two things it lacks: canvas strokes, and HTTP.
import { start } from './host.js'
import { drawStrokes } from './strokes.js'

document.querySelector('[data-surface]').id = 'surface'

let host = null
let pumping = false

const app = await start({
  onPaint(frame, ink, scale) {
    drawStrokes(ink, frame, scale)
    if (host) pump()
  },
})
host = app
performance.mark('ready')
pump()

// Sends each request the app has queued and hands back the answer.
async function pump() {
  if (pumping) return
  pumping = true
  try {
    for (let call = takeCall(); call; call = takeCall()) {
      const { status, body } = await send(call)
      deliver(status, body)
      host.send()
    }
  } finally {
    pumping = false
  }
}

async function send({ method, path, body }) {
  try {
    const r = await fetch(path, body ? { method, body, headers: { 'Content-Type': 'application/json' } } : { method })
    return { status: r.status, body: await r.text() }
  } catch {
    return { status: 0, body: '' }
  }
}

function withBytes(size, use) {
  const e = host.ui.exports
  const at = e.blood_alloc(size, 16) >>> 0
  if (!at) throw Error('Out of memory')
  try { return use(e, at) } finally { e.blood_free(at, size) }
}

function takeCall() {
  const need = host.ui.exports.take_call(host.ui.handle, 0, 0) >>> 0
  if (!need) return null
  return withBytes(need, (e, at) => {
    e.take_call(host.ui.handle, at, need)
    return JSON.parse(new TextDecoder().decode(new Uint8Array(e.memory.buffer, at, need)))
  })
}

function deliver(status, body) {
  const bytes = new TextEncoder().encode(body)
  withBytes(bytes.length || 1, (e, at) => {
    new Uint8Array(e.memory.buffer, at, bytes.length).set(bytes)
    e.deliver_reply(host.ui.handle, status, at, bytes.length)
  })
}
