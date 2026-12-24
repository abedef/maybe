// Drives headless Chrome over its debugging protocol: load, measure, click, type, screenshot.
// node tools/drive.mjs [--no-gpu]
import { spawn } from 'node:child_process'
import { writeFileSync } from 'node:fs'
const dir = new URL('..', import.meta.url).pathname
const gpu = !process.argv.includes('--no-gpu')
const tag = gpu ? 'webgpu' : 'canvas2d'
const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', `--user-data-dir=${dir}.chrome-${tag}`, '--no-first-run', '--remote-debugging-port=0', '--window-size=1100,760', ...(gpu ? [] : ['--disable-gpu', '--disable-features=WebGPU', '--disable-blink-features=WebGPU']), 'about:blank'])
const ws = await new Promise(r => { let b = ''; chrome.stderr.on('data', d => { b += d; const m = b.match(/DevTools listening on (ws:\S+)/); if (m) r(m[1]) }) })
const port = new URL(ws).port
const page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type === 'page')
const sock = new WebSocket(page.webSocketDebuggerUrl)
await new Promise(r => sock.onopen = r)
let id = 0; const waits = new Map()
sock.onmessage = m => { const d = JSON.parse(m.data); if (d.id) waits.get(d.id)(d); else if (d.method === 'Runtime.exceptionThrown') console.log('EXCEPTION', d.params.exceptionDetails.exception?.description ?? d.params.exceptionDetails.text); else if (d.method === 'Runtime.consoleAPICalled') console.log('console', ...d.params.args.map(a => a.value ?? a.description)) }
const cdp = (method, params = {}) => new Promise(r => { waits.set(++id, d => r(d.result ?? d.error)); sock.send(JSON.stringify({ id, method, params })) })
const js = async e => { const r = await cdp('Runtime.evaluate', { expression: e, awaitPromise: true, returnByValue: true }); return r.exceptionDetails ? 'ERR ' + r.exceptionDetails.exception?.description : r.result.value }
const sleep = ms => new Promise(r => setTimeout(r, ms))
const shot = async n => writeFileSync(`${dir}shots/${tag}-${n}.png`, Buffer.from((await cdp('Page.captureScreenshot', { format: 'png' })).data, 'base64'))
const click = async (x, y) => { for (const type of ['mouseMoved', 'mousePressed', 'mouseReleased']) await cdp('Input.dispatchMouseEvent', { type, x, y, button: type === 'mouseMoved' ? 'none' : 'left', clickCount: 1 }) }
const controls = () => js(`[...document.querySelectorAll('#access button, #access input')].map(b => b.tagName + ' ' + (b.getAttribute('aria-label') ?? '') + ' desc=' + (b.getAttribute('aria-description') ?? b.title) + (b.value ? '=' + b.value : '') + (b.getAttribute('aria-pressed') ? ' pressed=' + b.getAttribute('aria-pressed') : '')).join(' | ')`)
const centre = q => js(`(() => { const r = [...document.querySelectorAll('#access button, #access input')].find(b => ((b.getAttribute('aria-label') ?? '') + (b.getAttribute('aria-description') ?? '')).startsWith(${JSON.stringify(q)})).getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2] })()`)
await cdp('Runtime.enable'); await cdp('Page.enable')
await cdp('Page.navigate', { url: 'http://127.0.0.1:8137/' })
await sleep(2500)
console.log('gpu adapter', await js(`navigator.gpu ? navigator.gpu.requestAdapter().then(a => a ? 'yes' : 'none') : 'no navigator.gpu'`))
console.log('error', await js(`document.getElementById('error').textContent`))
console.log('timing ms', await js(`JSON.stringify({ ready: performance.getEntriesByName('ready')[0]?.startTime, wasm: performance.getEntriesByType('resource').filter(r => r.name.endsWith('wasm')).map(r => r.responseEnd - r.startTime) })`))
console.log('controls', await controls())
await shot('1-loaded')
await click(...await centre('Add')); await sleep(500); await shot('2-added')
await click(...await centre('Filter')); await sleep(200)
for (const c of 'coffee') await cdp('Input.dispatchKeyEvent', { type: 'char', text: c })
await sleep(400); console.log('typed', await controls()); await shot('3-filtered')
await click(...await centre('Savings')); await sleep(400); console.log('second account', await controls()); await shot('4-savings')
await cdp('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Tab', code: 'Tab', windowsVirtualKeyCode: 9 }); await sleep(200)
console.log('after Tab, focus on', await js(`document.activeElement.tagName + ' ' + (document.activeElement.getAttribute('aria-label') ?? '')`))
console.log('ax tree', JSON.stringify((await cdp('Accessibility.getFullAXTree')).nodes.filter(n => !n.ignored && n.name?.value).map(n => n.role.value + ':' + n.name.value)))
console.log('memory', await js(`performance.memory.usedJSHeapSize`))
sock.close(); chrome.kill()
