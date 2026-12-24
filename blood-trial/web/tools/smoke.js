// The page in a real browser: smoke.js SITE [--headed]. Serves SITE (built by ../build.sh) on a free
// port of this computer and drives it with Playwright. Exit status: 0 all checks passed, 1 a check
// failed, 3 no browser could be started (which ../smoke.sh reports as skipped).
//
// The window is drawn on a canvas, so figures are read from what `ui.web` gives a screen reader: every
// account row is a button described as "Name $balance".
const fs = require('fs')
const http = require('http')
const path = require('path')
const { chromium } = require('playwright')

const site = path.resolve(process.argv[2] || '.blood/web')
const KEY = 'maybe.ledger'
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.wasm': 'application/wasm', '.wgsl': 'text/plain' }
const DEMO = ['Everyday checking $8,791.00', 'Rainy day savings $9,165.61', 'Credit card $385.10, owed', 'Flat $215,000.00']

const server = http.createServer((req, res) => {
  const name = decodeURIComponent(new URL(req.url, 'http://x').pathname).replace(/^\/$/, '/index.html')
  const file = path.join(site, path.normalize(name))
  if (!file.startsWith(site + path.sep) || !fs.existsSync(file)) return void res.writeHead(404).end()
  res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] ?? 'application/octet-stream', 'Cache-Control': 'no-cache' })
  fs.createReadStream(file).pipe(res)
})

const expect = (ok, what) => { if (!ok) throw Error(what) }
const same = (got, want, what) => expect(JSON.stringify(got) === JSON.stringify(want), `${what}: got ${JSON.stringify(got)}, expected ${JSON.stringify(want)}`)

const accounts = page => page.locator('#access button[aria-description]').evaluateAll(all => all.map(b => b.ariaDescription))
const stored = page => page.evaluate(key => localStorage.getItem(key), KEY)
const banner = page => page.locator('#error').evaluate(p => p.hidden ? '' : p.textContent)
const note = page => page.locator('#note').textContent()
const field = (page, hint) => page.locator(`#access input[aria-label="${hint}"]`)
const button = (page, name) => page.locator(`#access button[aria-label="${name}"]`)

// The buttons `ui.web` lays over the canvas are for a screen reader and take no pointer: the pointer goes
// to the window underneath, as a user's does.
async function press(page, name) {
  const box = await button(page, name).boundingBox()
  await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2)
}

// Waits until the first account reads `text`; the error names what it read instead.
async function shows(page, text) {
  try {
    await page.waitForFunction(want => document.querySelector('#access button[aria-description]')?.ariaDescription === want, text, { timeout: 20_000 })
  } catch {
    throw Error(`expected the first account to read ${JSON.stringify(text)}, the accounts read ${JSON.stringify(await accounts(page))}, the banner ${JSON.stringify(await banner(page))}`)
  }
}

async function fill(page, hint, text) {
  await field(page, hint).click()
  await page.keyboard.press('ControlOrMeta+A')
  await page.keyboard.type(text)
}

// Records money in the account on screen; `how` is the last step, a click on Add or Enter in the amount.
async function add(page, name, amount, flow = 'Money in', how = 'click') {
  await fill(page, 'Corner Coffee', name)
  await press(page, flow)
  await fill(page, '0.00', amount)
  if (how === 'click') await press(page, 'Add')
  else await page.keyboard.press('Enter')
}

const BROKEN = '{"version":1,"accounts":['
// Every line well formed, but the balance does not fit: only the module's own check refuses this.
const TOO_LARGE = '{"version":1,"accounts":[{"id":1,"name":"Edge","kind":"checking","currency":"USD","opening":"922337203685477.0000","opened":"2026-12-01"}],"transactions":[{"id":1,"account":1,"day":"2026-12-02","name":"up","amount":"5.0000"},{"id":2,"account":1,"day":"2026-12-03","name":"down","amount":"-10.0000"}]}'

const checks = {
  async 'the demo ledger loads and nothing is stored'({ page }) {
    await page.goto('/')
    await shows(page, DEMO[0])
    same(await accounts(page), DEMO, 'accounts')
    same(await banner(page), '', 'banner')
    expect(await page.locator('#error').isHidden(), 'the banner is on screen with nothing to say')
    same(await stored(page), null, 'stored')
    same(await page.evaluate(() => document.documentElement.dataset.theme), 'light', 'theme')
  },

  async 'money in changes the balance, and a reload keeps it'({ page }) {
    await page.goto('/')
    await shows(page, DEMO[0])
    await add(page, 'Smoke refund', '12.34')
    await shows(page, 'Everyday checking $8,803.34')
    const first = await stored(page)
    expect(first?.includes('"name":"Smoke refund","amount":"12.3400"'), `the change is not in what is stored: ${first?.slice(-200)}`)
    // A second change in the same tab, with no reload and no other tab in between.
    await add(page, 'Second', '1.00')
    await shows(page, 'Everyday checking $8,804.34')
    expect((await stored(page)).includes('"name":"Second"'), 'a second change is not stored')
    same(await banner(page), '', 'banner after a second change')
    const text = await stored(page)
    await page.reload()
    await shows(page, 'Everyday checking $8,804.34')
    same(await stored(page), text, 'stored after the reload')
    // The reloaded page goes on storing: what it read at the start is what is stored.
    await add(page, 'After the reload', '1.00')
    await shows(page, 'Everyday checking $8,805.34')
    expect((await stored(page)).includes('"name":"After the reload"'), 'a change after the reload is not stored')
    same(await banner(page), '', 'banner')
  },

  async 'Enter in a field submits, Enter on Money in does not'({ page }) {
    await page.goto('/')
    await shows(page, DEMO[0])
    await fill(page, 'Corner Coffee', 'By Enter')
    await fill(page, '0.00', '1.00')
    await button(page, 'Money in').focus()
    await page.keyboard.press('Enter')
    await page.waitForTimeout(300)
    same(await stored(page), null, 'stored after Enter on the button')
    await add(page, 'By Enter', '1.00', 'Money in', 'Enter')
    await shows(page, 'Everyday checking $8,792.00')
  },

  async '?rows=-1 shows the demo ledger and does not crash'({ page }) {
    await page.goto('/?rows=-1')
    await shows(page, DEMO[0])
    same(await banner(page), '', 'banner')
    same(await stored(page), null, 'stored')
    expect(await page.locator('#load').isDisabled(), 'a ledger file can be loaded into a page that stores nothing')
  },

  async '?rows=150 adds transactions and stores nothing'({ page }) {
    await page.goto('/?rows=150')
    await shows(page, 'Everyday checking $21,146.75')
    await add(page, 'Not kept', '1.00')
    await shows(page, 'Everyday checking $21,147.75')
    same(await stored(page), null, 'stored')
  },

  async 'a corrupt stored ledger shows the banner and is left as it is'({ page }) {
    for (const bad of [BROKEN, TOO_LARGE, '']) {
      await page.goto('/')
      await page.evaluate(([key, text]) => localStorage.setItem(key, text), [KEY, bad])
      await page.reload()
      await shows(page, DEMO[0])
      expect((await banner(page)).includes('cannot be read'), `no banner for ${bad.slice(0, 40)}: ${await banner(page)}`)
      await add(page, 'Lost', '5.00')
      await shows(page, 'Everyday checking $8,796.00')
      same(await stored(page), bad, 'stored')
    }
  },

  async '?start=empty starts with nothing, and an account made there is kept'({ page }) {
    await page.goto('/?start=empty')
    await field(page, 'Everyday checking').waitFor()
    same(await accounts(page), [], 'accounts')
    same(await stored(page), null, 'stored')
    await page.keyboard.type('Smoke savings')
    await page.keyboard.press('Enter')
    await shows(page, 'Smoke savings $0.00')
    expect((await stored(page))?.includes('"name":"Smoke savings"'), 'the account is not stored')
    await page.goto('/?start=empty')
    await shows(page, 'Smoke savings $0.00')
    same(await banner(page), '', 'banner')
  },

  async 'a second tab shows a change, and a change made on a ledger another tab replaced is refused'({ page, context }) {
    const other = await context.newPage()
    await page.goto('/')
    await other.goto('/')
    await shows(page, DEMO[0])
    await shows(other, DEMO[0])
    await add(page, 'Smoke refund', '12.34')
    await shows(other, 'Everyday checking $8,803.34')
    // The tab that was told of a change can make the next one.
    await add(other, 'Answer', '1.00', 'Money out')
    await shows(page, 'Everyday checking $8,802.34')
    same(await banner(other), '', 'banner in the second tab')
    await add(page, 'Again', '1.00')
    await shows(other, 'Everyday checking $8,803.34')
    same(await banner(page), '', 'banner in the first tab')
    // A tab hears nothing of what it stores itself, so this leaves `other` where a tab is in the moment
    // between another tab's change and the event that tells of it.
    const theirs = (await stored(page)).replace('12.3400', '20.0000')
    await other.evaluate(([key, text]) => localStorage.setItem(key, text), [KEY, theirs])
    await shows(page, 'Everyday checking $8,811.00')
    await add(other, 'Late', '1.00')
    await shows(other, 'Everyday checking $8,811.00')
    expect((await banner(other)).includes('Another tab changed the ledger first'), `banner: ${await banner(other)}`)
    same(await stored(other), theirs, 'stored after the refused change')
    // From the stored ledger on, the tab stores again and the notice goes.
    await add(other, 'After', '1.00')
    await shows(other, 'Everyday checking $8,812.00')
    await shows(page, 'Everyday checking $8,812.00')
    same(await banner(other), '', 'banner after the next change')
    expect((await stored(page)).includes('"name":"After"') && !(await stored(page)).includes('"name":"Late"'), 'stored')
  },

  async 'two tabs that change the ledger at the same moment: each change is stored, or its tab says it was lost'({ page, context }) {
    const other = await context.newPage()
    await page.goto('/')
    await other.goto('/')
    await shows(page, DEMO[0])
    await shows(other, DEMO[0])
    for (let round = 1; round <= 4; round++) {
      const tabs = [[page, `Left ${round}`], [other, `Right ${round}`]]
      for (const [tab, name] of tabs) {
        await tab.bringToFront()
        await fill(tab, 'Corner Coffee', name)
        await fill(tab, '0.00', '1.00')
      }
      await Promise.all(tabs.map(([tab]) => tab.keyboard.press('Enter')))
      // Both tabs settle on one ledger, and it is the stored one.
      await page.waitForTimeout(500)
      const text = await stored(page)
      same(await stored(other), text, `round ${round}: what the two tabs see stored`)
      same(await accounts(other), await accounts(page), `round ${round}: the two tabs' accounts`)
      for (const [tab, name] of tabs) {
        const kept = text.includes(`"name":"${name}"`)
        const said = (await banner(tab)).includes('was not kept')
        expect(kept || said, `round ${round}: "${name}" is not stored and its tab says nothing`)
        expect(!(kept && said), `round ${round}: "${name}" is stored and its tab says it was lost`)
      }
      expect(tabs.some(([, name]) => text.includes(`"name":"${name}"`)), `round ${round}: neither change is stored`)
    }
  },

  async 'the ledger downloads as a file, and a file loads only if it holds a ledger'({ page, answers }) {
    await page.goto('/')
    await shows(page, DEMO[0])
    await add(page, 'Smoke refund', '12.34')
    await shows(page, 'Everyday checking $8,803.34')
    const mine = await stored(page)
    const [download] = await Promise.all([page.waitForEvent('download'), page.locator('#download').click()])
    expect(/^maybe-ledger-\d{4}-\d\d-\d\d\.json$/.test(download.suggestedFilename()), `file name ${download.suggestedFilename()}`)
    same(fs.readFileSync(await download.path(), 'utf8'), mine, 'downloaded text')

    const choose = async (name, text) => {
      const [chooser] = await Promise.all([page.waitForEvent('filechooser'), page.locator('#load').click()])
      await chooser.setFiles({ name, mimeType: 'application/json', buffer: Buffer.from(text) })
    }
    for (const bad of [BROKEN, TOO_LARGE, '', mine.replace('USD', 'EUR')]) {
      await page.locator('#note').evaluate(n => { n.textContent = '' })
      await choose('bad.json', bad)
      await page.waitForFunction(() => document.getElementById('note').textContent.includes('does not hold a ledger'))
      same(await stored(page), mine, 'stored after a bad file')
      same(await accounts(page), ['Everyday checking $8,803.34', ...DEMO.slice(1)], 'accounts after a bad file')
    }
    const theirs = mine.replace('12.3400', '20.0000')
    answers.accept = false
    await choose('theirs.json', theirs)
    await page.waitForFunction(() => document.getElementById('note').textContent === 'Nothing was changed.')
    same(await stored(page), mine, 'stored after saying no')
    answers.accept = true
    await choose('theirs.json', theirs)
    await shows(page, 'Everyday checking $8,811.00')
    await page.waitForFunction(() => document.getElementById('note').textContent === 'Loaded theirs.json.')
    same(await stored(page), theirs, 'stored after loading')
    await page.reload()
    await shows(page, 'Everyday checking $8,811.00')

    // A file is also the way back from a stored ledger that cannot be read.
    await page.evaluate(([key, text]) => localStorage.setItem(key, text), [KEY, BROKEN])
    await page.reload()
    await shows(page, DEMO[0])
    expect((await banner(page)).includes('cannot be read'), 'no banner')
    await choose('mine.json', mine)
    await shows(page, 'Everyday checking $8,803.34')
    same(await banner(page), '', 'banner after loading')
    same(await stored(page), mine, 'stored after loading over a corrupt one')
    same(answers.asked, 7, 'times asked before replacing')
  },
}

async function main() {
  let browser
  try {
    browser = await chromium.launch({ headless: !process.argv.includes('--headed') })
  } catch (err) {
    const why = String(err.message).split('\n')[0]
    // Only a browser that is not there is a reason to skip; one that is there and will not start is a failure.
    const missing = /Executable doesn't exist|browser.*not found|ENOENT/i.test(err.message)
    console.error(`web smoke test: ${missing ? 'no browser' : 'the browser did not start'}: ${why}`)
    process.exit(missing ? 3 : 1)
  }
  await new Promise(done => server.listen(0, '127.0.0.1', done))
  const baseURL = `http://127.0.0.1:${server.address().port}`
  const only = process.argv.find(a => a.startsWith('--only='))?.slice(7)
  let failed = 0
  for (const [name, check] of Object.entries(checks)) {
    if (only && !name.includes(only)) continue
    // A context of its own: nothing stored by one check reaches the next.
    const context = await browser.newContext({ baseURL, viewport: { width: 1200, height: 800 }, acceptDownloads: true })
    const errors = []
    const answers = { accept: true, asked: 0 }
    context.on('page', page => {
      page.on('pageerror', err => errors.push(err.message))
      page.on('dialog', dialog => { answers.asked += 1; return answers.accept ? dialog.accept() : dialog.dismiss() })
    })
    try {
      await check({ page: await context.newPage(), context, answers })
      same(errors, [], 'errors on the page')
      console.log(`  pass ${name}`)
    } catch (err) {
      failed += 1
      console.log(`  FAIL ${name}\n       ${String(err.message).split('\n')[0]}${errors.length ? `\n       page errors: ${errors.join('; ')}` : ''}`)
    }
    await context.close()
  }
  await browser.close()
  server.close()
  const ran = Object.keys(checks).filter(n => !only || n.includes(only)).length
  if (!ran) {
    console.log(`web smoke test: no check has "${only}" in its name`)
    process.exit(1)
  }
  console.log(failed ? `web smoke test: ${failed} of ${ran} checks failed` : `web smoke test: ok, ${ran} checks`)
  process.exit(failed ? 1 : 0)
}

main().catch(err => {
  console.error(err)
  process.exit(1)
})
