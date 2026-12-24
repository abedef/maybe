// Starts Blood's browser host and does what a WebAssembly module cannot do itself: says what day it is,
// and keeps the ledger in this browser's localStorage.
import { start } from './host.js'
import { EV } from './abi.js'
import { drawStrokes } from './strokes.js'

const KEY = 'maybe.ledger'
const query = new URLSearchParams(location.search)
// `?rows=N` opens a demo ledger with N more transactions, to try long lists. It is never stored.
// The module takes at most 200,000 (`MOST_EXTRA`); anything that is not a count means none.
const rows = Math.min(Math.max(Math.trunc(Number(query.get('rows'))) || 0, 0), 200_000)

const banner = document.getElementById('error')
const say = text => {
  banner.textContent = text
  banner.hidden = !text
}

// Exported for measuring from the console: `(await import('/app.js')).host`.
export let host = null
let storing = !query.has('rows')

document.querySelector('[data-surface]').id = 'surface'
host = await start({
  onPaint(frame, ink, scale) {
    drawStrokes(ink, frame, scale)
    if (!host || host.ui.dead) return
    document.documentElement.dataset.theme = host.ui.exports.is_dark(host.ui.handle) ? 'dark' : 'light'
    save()
  },
}).catch(err => {
  say(`The window could not start: ${err?.message ?? err}`)
  throw err
})

try {
  open()
} catch (err) {
  // A trap in the module: the window is dead, and nothing more will be stored.
  stop(`The ledger could not be opened: ${err?.message ?? err}.`)
  throw err
}
// The host moves the browser's focus with Blood's only while the window has it.
document.getElementById('surface').focus({ preventScroll: true })
host.send()
performance.mark('ready')

// An empty field's hint is not drawn by `ui.web`, which passes it on as the input's name only.
const hint = () => {
  for (const input of document.querySelectorAll('#access input')) {
    if (input.placeholder !== input.ariaLabel) input.placeholder = input.ariaLabel
  }
}
new MutationObserver(hint).observe(document.getElementById('access'), { subtree: true, childList: true, attributeFilter: ['aria-label'] })
hint()

setInterval(newDay, 60_000)
document.addEventListener('visibilitychange', newDay)

// Another tab stored a change: show that ledger, so that this tab's next change does not undo it.
addEventListener('storage', e => {
  if (!storing || e.key !== KEY || !e.newValue) return
  if (begin(e.newValue)) host.send()
  else stop('Another tab stored a ledger this one cannot read.')
})

document.addEventListener('keydown', e => {
  if (e.isComposing || e.defaultPrevented) return
  if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 'f') {
    e.preventDefault()
    call('find_transaction')
    host.send()
  } else if (e.key === 'Enter' && e.target.tagName === 'INPUT') {
    // `ui.web` leaves Enter in a field to the page; `screen` submits the form on it.
    e.preventDefault()
    if (!e.repeat) host.send(EV.key, 0, 13)
  }
})

// Blood counts days from 1970 on the user's own calendar.
function today() {
  const now = new Date()
  return Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()) / 86_400_000
}

function newDay() {
  if (host.ui.dead) return
  call('set_today', today())
  host.send()
}

function call(name, ...args) { return host.ui.exports[name](host.ui.handle, ...args) }

function open() {
  if (!storing) return void call('begin_ledger', today(), rows, 0, 0)
  let text = null
  try {
    text = localStorage.getItem(KEY)
  } catch {
    stop('This browser does not let the page store anything.')
  }
  if (text !== null && begin(text)) return
  if (text !== null) stop('The ledger stored in this browser cannot be read. It was left as it is, and this is the demo ledger.')
  if (query.get('start') === 'empty') call('begin_empty', today())
  else call('begin_ledger', today(), 0, 0, 0)
}

function begin(text) {
  const bytes = new TextEncoder().encode(text)
  return withBytes(Math.max(bytes.length, 1), (at, memory) => {
    new Uint8Array(memory.buffer, at, bytes.length).set(bytes)
    // An empty text would ask for the demo ledger.
    return !!bytes.length && !!call('begin_ledger', today(), 0, at, bytes.length)
  })
}

// Runs in the same task as the paint that shows a change, so nothing is shown as done before it is stored.
function save() {
  const n = storing ? call('pack_ledger') >>> 0 : 0
  if (!n) return
  let text
  try {
    text = withBytes(n, (at, memory) => {
      if (call('read_ledger', at, n) >>> 0 !== n) throw Error('short')
      return new TextDecoder().decode(new Uint8Array(memory.buffer, at, n))
    })
  } catch {
    // The module counts this change as stored, so say that it is not.
    return stop('The last change could not be written out for storing, probably for lack of memory.')
  }
  try {
    localStorage.setItem(KEY, text)
  } catch {
    stop('The browser refused to store the last change, probably because the ledger is too large for it.')
  }
}

function stop(why) {
  storing = false
  say(`${why} Changes made here will be lost when this page is closed or reloaded.`)
}

function withBytes(size, use) {
  const { blood_alloc, blood_free, memory } = host.ui.exports
  const at = blood_alloc(size, 16) >>> 0
  if (!at) throw Error('Out of memory')
  try { return use(at, memory) } finally { blood_free(at, size) }
}
