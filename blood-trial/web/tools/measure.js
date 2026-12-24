// Times reading a large stored ledger in a browser: measure.js SITE [ROWS...] (default 20000 200000).
// For each size it takes the text of the demo ledger with that many more transactions from a `?rows=`
// page, then on a fresh page times the module reading it (`begin_ledger`: JSON, the checks of
// `read_book`, the first statement), the same from localStorage through a reload, and one change.
// Not a test: it prints what it measured. Used for the table in ../README.md.
const fs = require('fs')
const http = require('http')
const path = require('path')
const { chromium } = require('playwright')

const site = path.resolve(process.argv[2] || '.blood/web')
const sizes = process.argv.slice(3).map(Number).filter(Boolean)
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.wasm': 'application/wasm' }
const server = http.createServer((req, res) => {
  const file = path.join(site, new URL(req.url, 'http://x').pathname.replace(/^\/$/, '/index.html'))
  if (!fs.existsSync(file)) return void res.writeHead(404).end()
  res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] ?? 'text/plain' })
  fs.createReadStream(file).pipe(res)
})
const mb = n => (n / 1048576).toFixed(1)

async function ready(page) {
  await page.waitForFunction(() => performance.getEntriesByName('ready').length > 0, null, { timeout: 600_000 })
}

async function main() {
  const browser = await chromium.launch()
  await new Promise(done => server.listen(0, '127.0.0.1', done))
  const baseURL = `http://127.0.0.1:${server.address().port}`
  for (const rows of sizes.length ? sizes : [20_000, 200_000]) {
    const context = await browser.newContext({ baseURL, viewport: { width: 1200, height: 800 } })
    const page = await context.newPage()
    page.on('pageerror', err => console.log(`  page error: ${err.message}`))
    await page.goto(`/?rows=${rows}`)
    await ready(page)
    // The text, by the exports the Download button uses.
    const made = await page.evaluate(async () => {
      const { host } = await import('/app.js')
      const e = host.ui.exports
      const t0 = performance.now()
      const n = e.export_ledger(host.ui.handle) >>> 0
      const at = e.blood_alloc(n, 16) >>> 0
      e.read_ledger(host.ui.handle, at, n)
      const text = new TextDecoder().decode(new Uint8Array(e.memory.buffer, at, n))
      e.blood_free(at, n)
      return { text, ms: performance.now() - t0, memory: e.memory.buffer.byteLength }
    })
    console.log(`${rows} more transactions: ${made.text.length} characters; writing them out took ${made.ms.toFixed(0)} ms; the ?rows page holds ${mb(made.memory)} MB`)

    // A fresh page on the demo ledger reads the text, as it would at the start or from a file.
    const fresh = await context.newPage()
    fresh.on('pageerror', err => console.log(`  page error: ${err.message}`))
    await fresh.goto('/')
    await ready(fresh)
    const read = await fresh.evaluate(async text => {
      const { host } = await import('/app.js')
      const e = host.ui.exports
      const before = e.memory.buffer.byteLength
      const bytes = new TextEncoder().encode(text)
      const at = e.blood_alloc(bytes.length, 16) >>> 0
      new Uint8Array(e.memory.buffer, at, bytes.length).set(bytes)
      const now = new Date()
      const today = Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()) / 86_400_000
      const t0 = performance.now()
      const ok = e.begin_ledger(host.ui.handle, today, 0, at, bytes.length)
      const ms = performance.now() - t0
      e.blood_free(at, bytes.length)
      return { ok, ms, before, after: e.memory.buffer.byteLength }
    }, made.text)
    console.log(`  begin_ledger on a fresh page: ${read.ok ? 'accepted' : 'REFUSED'} in ${read.ms.toFixed(0)} ms; WebAssembly memory ${mb(read.before)} -> ${mb(read.after)} MB`)

    // The same through localStorage and a reload, as a returning user gets it.
    const kept = await fresh.evaluate(text => {
      try { localStorage.setItem('maybe.ledger', text); return true } catch (err) { return String(err.name) }
    }, made.text)
    if (kept !== true) {
      console.log(`  localStorage refused the text (${kept}), so the reload was not measured`)
    } else {
      const t0 = Date.now()
      await fresh.reload()
      await ready(fresh)
      const after = await fresh.evaluate(async () => {
        const { host } = await import('/app.js')
        const t0 = performance.now()
        const got = localStorage.getItem('maybe.ledger')
        return { memory: host.ui.exports.memory.buffer.byteLength, ready: performance.getEntriesByName('ready')[0].startTime, banner: document.getElementById('error').hidden ? '' : document.getElementById('error').textContent, first: document.querySelector('#access button[aria-description]')?.ariaDescription, getItem: performance.now() - t0, length: got.length }
      })
      console.log(`  reload from localStorage: ready ${after.ready.toFixed(0)} ms after navigation (${Date.now() - t0} ms on the clock); memory ${mb(after.memory)} MB; reading the stored text back takes ${after.getItem.toFixed(1)} ms; shows ${after.first}; banner ${JSON.stringify(after.banner)}`)
      // One change: type a name and an amount and press Enter, then wait until it is stored.
      await fresh.locator('#access input[aria-label="Corner Coffee"]').click()
      await fresh.keyboard.type('Measured')
      await fresh.locator('#access input[aria-label="0.00"]').click()
      await fresh.keyboard.type('1.00')
      const c0 = Date.now()
      await fresh.keyboard.press('Enter')
      await fresh.waitForFunction(() => localStorage.getItem('maybe.ledger').includes('"name":"Measured"'), null, { timeout: 600_000, polling: 5 })
      const memory = await fresh.evaluate(async () => (await import('/app.js')).host.ui.exports.memory.buffer.byteLength)
      console.log(`  one change, from Enter to stored: ${Date.now() - c0} ms on the clock; memory ${mb(memory)} MB`)
    }
    await context.close()
  }
  await browser.close()
  server.close()
}

main().catch(err => { console.error(err); process.exit(1) })
