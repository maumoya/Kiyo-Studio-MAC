// Draws the Kiyo app icon: a professional camera lens inside a green ring with three serpent heads.
// Full-bleed square art; macOS masks it to its own shape (no inner plate).
// Usage: swift driver/make-icon.swift <out.png> [size]
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "icon_1024.png"
let S = CGFloat(args.count > 2 ? Double(args[2])! : 1024)
let k = S / 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setAllowsAntialiasing(true)
ctx.interpolationQuality = .high
let c = CGPoint(x: S / 2, y: S / 2)
// Small sizes: 0 at 512 px and up, 1 at 32 px and below. More green ring, less fine lens detail.
let em = max(0, min(1, log2(512 / S) / 4))

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}
func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
    rgb(CGFloat((v >> 16) & 255) / 255, CGFloat((v >> 8) & 255) / 255, CGFloat(v & 255) / 255, a)
}
func grad(_ cols: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: cols as CFArray, locations: locs)!
}
func disc(_ r: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil) }
func ring(_ r0: CGFloat, _ r1: CGFloat) -> CGPath {
    let p = CGMutablePath(); p.addPath(disc(r1)); p.addPath(disc(r0)); return p
}
func fillRadial(_ path: CGPath, _ g: CGGradient, from: CGPoint, r0: CGFloat, to: CGPoint, r1: CGFloat, eo: Bool = false) {
    ctx.saveGState(); ctx.addPath(path); eo ? ctx.clip(using: .evenOdd) : ctx.clip()
    ctx.drawRadialGradient(g, startCenter: from, startRadius: r0, endCenter: to, endRadius: r1,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}
func fillLinear(_ path: CGPath, _ g: CGGradient, _ a: CGPoint, _ b: CGPoint, eo: Bool = false) {
    ctx.saveGState(); ctx.addPath(path); eo ? ctx.clip(using: .evenOdd) : ctx.clip()
    ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}
let top = CGPoint(x: c.x, y: S), bottom = CGPoint(x: c.x, y: 0)

// 1. Background: graphite, full bleed, soft top light.
fillRadial(CGPath(rect: CGRect(x: 0, y: 0, width: S, height: S), transform: nil),
           grad([hex(0x23272E), hex(0x111317), hex(0x060708)], [0, 0.55, 1]),
           from: CGPoint(x: c.x, y: S * 0.78), r0: 0, to: c, r1: S * 0.78)

// 2. Serpent ring: green ring, three original serpent heads grow out of it. Whole mark scaled 0.8 to fit.
ctx.translateBy(x: c.x, y: c.y); ctx.scaleBy(x: 0.8, y: 0.8); ctx.translateBy(x: -c.x, y: -c.y)
let green = hex(0x44E52D)
// Ring band: thicker at big sizes too; bodies leave it tangentially at the band centre with the same width,
// so the ring stays a perfect circle (no bulges, no even-odd holes where they overlap).
let rIn = 356 - 24 * em, rOut = 412 + 8 * em, rMid = (rIn + rOut) / 2, band = rOut - rIn
func P(_ ang: CGFloat, _ r: CGFloat) -> CGPoint { CGPoint(x: c.x + cos(ang) * r * k, y: c.y + sin(ang) * r * k) }
let art = CGMutablePath(), eyes = CGMutablePath(), tongues = CGMutablePath()
for i in 0..<3 {
    let base = CGFloat(i) * 2 * .pi / 3 + .pi / 2 - 1.05
    var pts: [CGPoint] = []
    for j in 0...40 { let t = CGFloat(j) / 40; pts.append(P(base + t * 1.25, rMid + 75 * t * t)) }
    let body = CGMutablePath(); body.addLines(between: pts)
    art.addPath(body.copy(strokingWithWidth: band * k, lineCap: .round, lineJoin: .round, miterLimit: 4))
    let e = pts[40], q = pts[38]; var dx = e.x - q.x, dy = e.y - q.y; let n = hypot(dx, dy); dx /= n; dy /= n
    let px = -dy, py = dx, u: CGFloat = 1.35 + 0.15 * em
    func H(_ f: CGFloat, _ s: CGFloat) -> CGPoint { CGPoint(x: e.x + (dx * f + px * s) * u * k, y: e.y + (dy * f + py * s) * u * k) }
    let head = CGMutablePath()
    head.move(to: H(-10, 26)); head.addLine(to: H(40, 52)); head.addLine(to: H(112, 18)); head.addLine(to: H(124, 0))
    head.addLine(to: H(112, -18)); head.addLine(to: H(40, -52)); head.addLine(to: H(-10, -26)); head.closeSubpath()
    art.addPath(head)
    for s: CGFloat in [24, -24] { let m = H(58, s); eyes.addPath(CGPath(ellipseIn: CGRect(x: m.x - 10 * k, y: m.y - 10 * k, width: 20 * k, height: 20 * k), transform: nil)) }
    tongues.move(to: H(122, 0)); tongues.addLine(to: H(150, 0)); tongues.addLine(to: H(166, 12)); tongues.move(to: H(150, 0)); tongues.addLine(to: H(166, -12))
}
ctx.saveGState(); ctx.setShadow(offset: .zero, blur: (14 + 16 * em) * k, color: hex(0x44E52D, 0.35 + 0.3 * em))
ctx.addPath(ring(rIn * k, rOut * k)); ctx.setFillColor(green); ctx.fillPath(using: .evenOdd)
ctx.addPath(art); ctx.fillPath(); ctx.restoreGState()
fillLinear(ring(rIn * k, rOut * k), grad([hex(0x70F255), hex(0x39D925), hex(0x169B18)], [0, 0.5, 1]), top, bottom, eo: true)
fillLinear(art, grad([hex(0x70F255), hex(0x39D925), hex(0x169B18)], [0, 0.5, 1]), top, bottom)
ctx.addPath(eyes); ctx.setFillColor(hex(0x050807)); ctx.fillPath()
ctx.saveGState(); ctx.addPath(tongues); ctx.setStrokeColor(green); ctx.setLineWidth((8 + 10 * em) * k); ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath(); ctx.restoreGState()

let ls = 1 - 0.1 * em
ctx.translateBy(x: c.x, y: c.y); ctx.scaleBy(x: ls, y: ls); ctx.translateBy(x: -c.x, y: -c.y)
// 3. Lens body: dark anodised barrel with knurled grip.
ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 30 * k, color: rgb(0, 0, 0, 0.7))
ctx.addPath(disc(348 * k)); ctx.setFillColor(hex(0x16181C)); ctx.fillPath(); ctx.restoreGState()
fillLinear(ring(300 * k, 348 * k), grad([hex(0x3A3F47), hex(0x1A1C20), hex(0x0C0D0F)], [0, 0.5, 1]), top, bottom, eo: true)
// knurl: fine radial ridges on the grip
ctx.saveGState(); ctx.addPath(ring(304 * k, 344 * k)); ctx.clip(using: .evenOdd)
for i in 0..<(em > 0.4 ? 0 : 48) {
    let a = CGFloat(i) / 48 * 2 * .pi
    ctx.move(to: CGPoint(x: c.x + cos(a) * 300 * k, y: c.y + sin(a) * 300 * k))
    ctx.addLine(to: CGPoint(x: c.x + cos(a) * 348 * k, y: c.y + sin(a) * 348 * k))
}
ctx.setStrokeColor(rgb(0, 0, 0, 0.55)); ctx.setLineWidth(4 * k); ctx.strokePath()
ctx.restoreGState()
// bevel edges
ctx.addPath(disc(347 * k)); ctx.setStrokeColor(rgb(1, 1, 1, 0.14)); ctx.setLineWidth(2 * k); ctx.strokePath()
ctx.addPath(disc(300 * k)); ctx.setStrokeColor(rgb(0, 0, 0, 0.8)); ctx.setLineWidth(4 * k); ctx.strokePath()

// 4. Front bezel with scale ticks and a green index mark.
fillLinear(ring(260 * k, 300 * k), grad([hex(0x0F1013), hex(0x22252B), hex(0x0A0B0D)], [0, 0.6, 1]), top, bottom, eo: true)
for i in 1..<12 {
    let a = CGFloat(i) / 12 * 2 * .pi + .pi / 2
    let r0 = 274 * k, r1 = 292 * k
    ctx.move(to: CGPoint(x: c.x + cos(a) * r0, y: c.y + sin(a) * r0))
    ctx.addLine(to: CGPoint(x: c.x + cos(a) * r1, y: c.y + sin(a) * r1))
}
ctx.setStrokeColor(rgb(1, 1, 1, 0.38)); ctx.setLineWidth(4 * k); ctx.strokePath()
// fine scale: 60 minor ticks between the major ones
for i in 0..<(em > 0.4 ? 0 : 60) where i % 5 != 0 {
    let a = CGFloat(i) / 60 * 2 * .pi + .pi / 2
    ctx.move(to: CGPoint(x: c.x + cos(a) * 280 * k, y: c.y + sin(a) * 280 * k))
    ctx.addLine(to: CGPoint(x: c.x + cos(a) * 290 * k, y: c.y + sin(a) * 290 * k))
}
ctx.setStrokeColor(rgb(1, 1, 1, 0.22)); ctx.setLineWidth(2 * k); ctx.strokePath()
ctx.addPath(CGPath(ellipseIn: CGRect(x: c.x - 7 * k, y: c.y + 276 * k, width: 14 * k, height: 14 * k), transform: nil))
ctx.setFillColor(green); ctx.fillPath()

// 5. Glass: deep element with multi-coating colour and an iris.
let glassR = 260 * k
fillRadial(disc(glassR), grad([hex(0x1B2433), hex(0x080B12), hex(0x020407)], [0, 0.55, 1]),
           from: CGPoint(x: c.x - 40 * k, y: c.y + 50 * k), r0: 0, to: c, r1: glassR)
// inner element rings (depth)
for (r, a) in [(206.0, 0.55), (168.0, 0.45), (122.0, 0.4)] {
    ctx.addPath(disc(CGFloat(r) * k)); ctx.setStrokeColor(rgb(0, 0, 0, CGFloat(a))); ctx.setLineWidth(10 * k); ctx.strokePath()
    ctx.addPath(disc(CGFloat(r + 6) * k)); ctx.setStrokeColor(rgb(0.55, 0.65, 0.8, 0.10)); ctx.setLineWidth(1.6 * k); ctx.strokePath()
}
// 7-blade iris
ctx.saveGState(); ctx.addPath(disc(160 * k)); ctx.clip()
let blades = 8
for i in 0..<blades {
    let a0 = CGFloat(i) / CGFloat(blades) * 2 * .pi + 0.2
    let a1 = a0 + 2 * .pi / CGFloat(blades)
    let p = CGMutablePath()
    p.move(to: CGPoint(x: c.x + cos(a0) * 78 * k, y: c.y + sin(a0) * 78 * k))
    p.addLine(to: CGPoint(x: c.x + cos(a0) * 170 * k, y: c.y + sin(a0) * 170 * k))
    p.addLine(to: CGPoint(x: c.x + cos(a1) * 170 * k, y: c.y + sin(a1) * 170 * k))
    p.addLine(to: CGPoint(x: c.x + cos(a1) * 78 * k, y: c.y + sin(a1) * 78 * k))
    p.closeSubpath()
    ctx.addPath(p); ctx.setFillColor(i % 2 == 0 ? hex(0x0B0E14) : hex(0x11151D)); ctx.fillPath()
    ctx.move(to: CGPoint(x: c.x + cos(a0) * 78 * k, y: c.y + sin(a0) * 78 * k))
    ctx.addLine(to: CGPoint(x: c.x + cos(a0) * 170 * k, y: c.y + sin(a0) * 170 * k))
    ctx.setStrokeColor(rgb(0.6, 0.7, 0.85, 0.18)); ctx.setLineWidth(2 * k); ctx.strokePath()
}
ctx.restoreGState()
// pupil (the eye's centre)
fillRadial(disc(80 * k), grad([hex(0x050A12), hex(0x17103B)], [0, 1]),
           from: CGPoint(x: c.x - 18 * k, y: c.y + 18 * k), r0: 0, to: c, r1: 80 * k)
// multi-coating reflections: violet and green arcs
ctx.saveGState(); ctx.addPath(disc(glassR)); ctx.clip()
fillRadial(disc(glassR), grad([hex(0x7A4DFF, 0.42), hex(0x7A4DFF, 0)], [0, 1]),
           from: CGPoint(x: c.x + 120 * k, y: c.y - 110 * k), r0: 0, to: CGPoint(x: c.x + 120 * k, y: c.y - 110 * k), r1: 150 * k)
fillRadial(disc(glassR), grad([hex(0x12351B, 0.9), hex(0x12351B, 0)], [0, 1]),
           from: CGPoint(x: c.x - 135 * k, y: c.y - 70 * k), r0: 0, to: CGPoint(x: c.x - 135 * k, y: c.y - 70 * k), r1: 110 * k)
ctx.restoreGState()
// specular highlights: a soft window reflection and a small hot spot
ctx.saveGState(); ctx.addPath(disc(glassR)); ctx.clip()
let hl = CGPath(ellipseIn: CGRect(x: c.x - 170 * k, y: c.y + 40 * k, width: 170 * k, height: 105 * k), transform: nil)
fillLinear(hl, grad([rgb(1, 1, 1, 0.12), rgb(1, 1, 1, 0)], [0, 1]),
           CGPoint(x: c.x - 120 * k, y: c.y + 170 * k), CGPoint(x: c.x - 40 * k, y: c.y + 60 * k))
ctx.restoreGState()
ctx.addPath(CGPath(ellipseIn: CGRect(x: c.x + 52 * k, y: c.y + 58 * k, width: 22 * k, height: 22 * k), transform: nil))
ctx.setFillColor(hex(0xD9DDE2, 0.9)); ctx.fillPath()
// glass rim
ctx.addPath(disc(glassR)); ctx.setStrokeColor(rgb(0, 0, 0, 0.9)); ctx.setLineWidth(8 * k); ctx.strokePath()
ctx.addPath(disc(glassR + 5 * k)); ctx.setStrokeColor(rgb(1, 1, 1, 0.12)); ctx.setLineWidth(2 * k); ctx.strokePath()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out) \(Int(S))px")
