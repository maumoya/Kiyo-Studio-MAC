// Draws the Kiyo app icon: a professional camera lens inside a thin green ring.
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

// 2. Green ring: solid accent, a faint halo only (not a light ring).
let green = hex(0x44E52D)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 10 * k, color: hex(0x44E52D, 0.25))
ctx.addPath(ring(368 * k, 402 * k)); ctx.setFillColor(green); ctx.fillPath(using: .evenOdd)
ctx.restoreGState()
fillLinear(ring(368 * k, 402 * k), grad([hex(0x7CF25E), hex(0x44E52D), hex(0x2A9A1A)], [0, 0.5, 1]), top, bottom, eo: true)

// 3. Lens body: dark anodised barrel with knurled grip.
ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 30 * k, color: rgb(0, 0, 0, 0.7))
ctx.addPath(disc(348 * k)); ctx.setFillColor(hex(0x16181C)); ctx.fillPath(); ctx.restoreGState()
fillLinear(ring(300 * k, 348 * k), grad([hex(0x3A3F47), hex(0x1A1C20), hex(0x0C0D0F)], [0, 0.5, 1]), top, bottom, eo: true)
// knurl: fine radial ridges on the grip
ctx.saveGState(); ctx.addPath(ring(304 * k, 344 * k)); ctx.clip(using: .evenOdd)
for i in 0..<48 {
    let a = CGFloat(i) / 48 * 2 * .pi
    ctx.move(to: CGPoint(x: c.x + cos(a) * 300 * k, y: c.y + sin(a) * 300 * k))
    ctx.addLine(to: CGPoint(x: c.x + cos(a) * 350 * k, y: c.y + sin(a) * 348 * k))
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
let blades = 7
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
