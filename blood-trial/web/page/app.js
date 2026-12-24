// Starts Blood's browser host and does what a WebAssembly module cannot do itself: says what day it is,
// keeps the ledger in this browser's localStorage, and writes it to a file or reads it from one.
import { start } from './host.js'
import { EV } from './abi.js'
import { drawStrokes } from './strokes.js'

const KEY = 'maybe.ledger'
// Beside the ledger: "ID PARENT", naming the stored version and the one it was made from.
const FROM = 'maybe.ledger.from'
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
// The stored text as this tab last read or wrote it. A change is stored only while that is still what is
// stored: otherwise another tab stored something this one has not shown, and writing would undo it.
let known = null
// The stored version this tab shows, and whether this tab made it. A browser may show a tab another tab's
// write only when it sends the event, so two tabs can both store "at once" and the check above passes in
// both. The tab whose version did not stay then learns from PARENT that the other was not made from its
// own, and says that its change was lost.
let mine = ''
let own = false
const from = () => (localStorage.getItem(FROM) ?? '').split(' ')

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

// Another tab stored a change: show that ledger. What is stored now is read, not what the event carries:
// when two tabs store at once, each gets the other's event, and both must end on the one that stayed.
addEventListener('storage', e => {
  if (!storing || e.key !== KEY || !e.newValue) return
  const text = localStorage.getItem(KEY)
  if (text === null || text === known) return
  const [id, parent] = from()
  const lost = own && parent !== mine
  if (begin(text)) {
    known = text
    mine = id
    own = false
    if (lost) say(passed = 'Another tab changed the ledger at the same moment, so the last change made here was not kept. This is the ledger as it is stored now.')
    host.send()
  } else stop('Another tab stored a ledger this one cannot read.')
})

const note = document.getElementById('note')
const file = document.getElementById('file')
document.getElementById('download').addEventListener('click', download)
document.getElementById('load').addEventListener('click', () => file.click())
// `?rows=` is for trying long lists and stores nothing, so there is nothing a file could replace.
document.getElementById('load').disabled = query.has('rows')
file.addEventListener('change', async () => {
  const chosen = file.files[0]
  file.value = ''
  if (chosen) load(chosen.name, await chosen.text().catch(() => null))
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
  known = text
  if (text !== null) mine = from()[0]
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
  let now
  try {
    now = localStorage.getItem(KEY)
  } catch {
    return stop('The browser refused to store the last change.')
  }
  if (now !== known) return overtaken(now)
  try {
    const id = `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}`
    localStorage.setItem(FROM, `${id} ${mine}`)
    localStorage.setItem(KEY, text)
    known = text
    mine = id
    own = true
    if (passed) say(passed = '')
  } catch {
    stop('The browser refused to store the last change, probably because the ledger is too large for it.')
  }
}

// Another tab stored a ledger after this one last read it, and its event has not arrived yet. Storing
// now would undo that tab's change without a word, so this tab's change gives way and is named as lost.
let passed = ''
function overtaken(now) {
  if (now === null || !begin(now)) {
    return stop('The ledger stored in this browser was changed from outside this tab, and the last change made here was not stored.')
  }
  known = now
  mine = from()[0]
  own = false
  say(passed = 'Another tab changed the ledger first, so the last change made here was not kept. This is the ledger as it is stored now.')
  // This runs while a frame is being painted; the stored ledger is drawn in the next one.
  setTimeout(() => host.ui.dead || host.send())
}

// The ledger on screen, as the text that is stored, in a file the browser saves.
function download() {
  let text
  try {
    const n = call('export_ledger') >>> 0
    text = withBytes(Math.max(n, 1), (at, memory) => {
      if (!n || call('read_ledger', at, n) >>> 0 !== n) throw Error('short')
      return new TextDecoder().decode(new Uint8Array(memory.buffer, at, n))
    })
  } catch {
    return void (note.textContent = 'The ledger could not be written out.')
  }
  const now = new Date()
  const link = document.createElement('a')
  link.href = URL.createObjectURL(new Blob([text], { type: 'application/json' }))
  link.download = `maybe-ledger-${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}.json`
  link.click()
  setTimeout(() => URL.revokeObjectURL(link.href), 60_000)
  note.textContent = `Downloaded ${link.download}.`
}

// Replaces the ledger with one from a file, if the module accepts it by the check it makes on a stored one.
function load(name, text) {
  if (host.ui.dead) return void (note.textContent = 'The window has stopped; reload the page first.')
  if (!confirm(`Replace the ledger in this browser with the one in ${name}? Download the present one first if you may want it back.`)) {
    return void (note.textContent = 'Nothing was changed.')
  }
  const bytes = new TextEncoder().encode(text ?? '')
  let loaded = false
  try {
    loaded = !!bytes.length && withBytes(bytes.length, (at, memory) => {
      new Uint8Array(memory.buffer, at, bytes.length).set(bytes)
      return !!call('load_ledger', at, bytes.length)
    })
  } catch {
    // Out of memory, or a trap: `host.ui.dead` says which, and nothing was replaced.
  }
  if (!loaded) return void (note.textContent = `${name} does not hold a ledger this page can read. Nothing was changed.`)
  // The user chose to replace what is stored, readable or not, so this tab stores again.
  try {
    known = localStorage.getItem(KEY)
    storing = true
    say(passed = '')
  } catch {
    // `open` has said that nothing can be stored here.
  }
  note.textContent = `Loaded ${name}.`
  host.send()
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
