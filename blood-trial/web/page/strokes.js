// Canvas 2D drawing for `View.canvas` strokes. `ui.web` sends them in every frame but its `render.js`
// draws only boxes and text. Lines and curves only: no arcs, dashes, tapered tails or clip rectangles.
// The layout is `StrokeInst` in Blood's `ui/gpu/abi.blood`.
import { decodeHalf } from './render.js'
import { STRIDE } from './abi.js'

const ROUND = 1
const BEZIER = 1

const toByte = v => Math.round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * v ** (1 / 2.4) - 0.055))

export function drawStrokes(ink, frame, scale) {
  const n = frame.strokeCount
  if (!n) return
  const d = new DataView(frame.strokes.buffer, frame.strokes.byteOffset, n * STRIDE.stroke)
  ink.save()
  ink.setTransform(scale, 0, 0, scale, 0, 0)
  for (let i = 0; i < n; i++) {
    const p = i * STRIDE.stroke
    const f = k => d.getFloat32(p + 4 * k, true)
    const [r, g, b, a] = [40, 42, 44, 46].map(at => decodeHalf(d.getUint16(p + at, true)))
    const kind = d.getUint32(p + 60, true)
    if (a <= 0 || kind > BEZIER) continue
    ink.strokeStyle = `rgba(${toByte(r / a)},${toByte(g / a)},${toByte(b / a)},${a})`
    ink.lineWidth = 2 * f(6)
    ink.lineCap = d.getUint32(p + 56, true) & ROUND ? 'round' : 'butt'
    ink.beginPath()
    ink.moveTo(f(0), f(1))
    if (kind === BEZIER) ink.quadraticCurveTo(f(2), f(3), f(4), f(5))
    else ink.lineTo(f(4), f(5))
    ink.stroke()
  }
  ink.restore()
}
