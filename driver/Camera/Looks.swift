// Kiyo Studio 0.4 looks: original characters that follow the mouth, eyes and brows, plus try-on
// (skin tone, haircut, clothes) and a cosmetic skin view. Every shape is drawn here in code; nothing is
// downloaded. Frames stay in the camera process and nothing is saved.
// The skin view is cosmetic only (texture and evenness). It is never a medical reading.
import Foundation
import CoreImage
import CoreGraphics

final class Looks {
    /// Face units: 1 = the distance between the eyes; (0, 0) = between the eyes, v grows up the face.
    private let K: CGFloat = 80                     // canvas pixels per face unit (face canvas)
    private let U0: CGFloat = 3, V0: CGFloat = 3.5  // face canvas covers u -3...3, v -3.5...3.2
    private let W = 480, H = 536
    private let KB: CGFloat = 60                    // body canvas: u -4.5...4.5, v -9...-1.3
    private let BU0: CGFloat = 4.5, BV0: CGFloat = 9
    private let BW = 540, BH = 462
    private let t0 = Date()
    private var browBase: [CGFloat?] = [nil, nil]
    private var cache: [String: CIImage] = [:]

    /// What the face is doing right now, in face units.
    private struct State {
        var open: CGFloat = 0           // mouth 0...1
        var blinkL: CGFloat = 0, blinkR: CGFloat = 0
        var brow: CGFloat = 0           // -1 frown ... 1 raised
        var mouth = CGPoint(x: 0, y: -1.3), nose = CGPoint(x: 0, y: -0.8)
        var t: CGFloat = 0
        var blink: CGFloat { (blinkL + blinkR) / 2 }
    }

    func render(_ img: CIImage, faces: [FaceInfo], mask: CIImage?, s: FXSettings, dt: CGFloat) -> CIImage {
        var o = img
        let ext = img.extent
        let t = CGFloat(Date().timeIntervalSince(t0))
        for (i, f) in faces.prefix(2).enumerated() {
            let st = state(f, index: i, t: t)
            if s.skinView != "off" { o = skinView(o, f, s.skinView, ext: ext) }
            if s.tone != "none" { o = tone(o, f, s.tone, ext: ext) }
            if s.outfit != "none" { o = outfit(o, f, s.outfit, mask: mask, ext: ext) }
            if s.hair != "none" { o = place(o, hair(s.hair, s.hairColor), f, body: false) }
            if s.character != "none" { o = place(o, character(s.character, st), f, body: false) }
        }
        return o.cropped(to: ext)
    }

    // MARK: face reading

    private func state(_ f: FaceInfo, index: Int, t: CGFloat) -> State {
        var st = State(); st.t = t
        let lips = f.innerLips.map { f.local($0) }
        if let lo = lips.map(\.y).min(), let hi = lips.map(\.y).max() {
            st.open = min(1, max(0, (hi - lo - 0.1) / 0.4))
            st.mouth = CGPoint(x: lips.map(\.x).reduce(0, +) / CGFloat(lips.count), y: (hi + lo) / 2)
        }
        let nose = f.nose.map { f.local($0) }
        if let low = nose.min(by: { $0.y < $1.y }) { st.nose = low }
        func blink(_ e: [CGPoint]) -> CGFloat {
            let l = e.map { f.local($0) }
            guard l.count >= 4, let x0 = l.map(\.x).min(), let x1 = l.map(\.x).max(),
                  let y0 = l.map(\.y).min(), let y1 = l.map(\.y).max(), x1 > x0 else { return 0 }
            return min(1, max(0, (0.25 - (y1 - y0) / (x1 - x0)) / 0.13))
        }
        let (a, _) = f.eyes
        let leftIsA = f.eyeA == a
        st.blinkL = blink(leftIsA ? f.leftEye : f.rightEye); st.blinkR = blink(leftIsA ? f.rightEye : f.leftEye)
        let brows = (f.leftBrow + f.rightBrow).map { f.local($0).y }
        if !brows.isEmpty {
            let y = brows.reduce(0, +) / CGFloat(brows.count)
            let base = browBase[index] ?? y
            st.brow = max(-1, min(1, (y - base) / 0.08))
            browBase[index] = base * 0.98 + y * 0.02   // learns this person's resting brows (~2 s)
        }
        return st
    }

    // MARK: placing a canvas on the face

    /// Maps a face canvas (or a body canvas) onto the picture so it turns and scales with the head.
    private func place(_ img: CIImage, _ art: CIImage, _ f: FaceInfo, body: Bool) -> CIImage {
        let k = body ? KB : K, u0 = body ? BU0 : U0, v0 = body ? BV0 : V0
        let tr = CGAffineTransform(translationX: -u0 * k, y: -v0 * k)
            .concatenating(CGAffineTransform(scaleX: f.unit / k, y: f.unit / k))
            .concatenating(CGAffineTransform(rotationAngle: body ? f.angle * 0.3 : f.angle))
            .concatenating(CGAffineTransform(translationX: f.eyeMid.x, y: f.eyeMid.y))
        return art.transformed(by: tr).composited(over: img)
    }

    private func canvas(body: Bool = false, _ draw: (CGContext, (CGFloat, CGFloat) -> CGPoint) -> Void) -> CIImage {
        let w = body ? BW : W, h = body ? BH : H, k = body ? KB : K, u0 = body ? BU0 : U0, v0 = body ? BV0 : V0
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CIImage.empty() }
        c.setLineJoin(.round); c.setLineCap(.round)
        draw(c) { u, v in CGPoint(x: (u + u0) * k, y: (v + v0) * k) }
        guard let cg = c.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: cg)
    }

    // MARK: drawing helpers

    private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// A smooth curve through the points (Catmull-Rom).
    private func smooth(_ pts: [CGPoint], closed: Bool = true) -> CGMutablePath {
        let p = CGMutablePath(), n = pts.count
        guard n > 2 else { return p }
        func at(_ i: Int) -> CGPoint { closed ? pts[(i + n) % n] : pts[max(0, min(n - 1, i))] }
        p.move(to: pts[0])
        for i in 0..<(closed ? n : n - 1) {
            let p0 = at(i - 1), p1 = at(i), p2 = at(i + 1), p3 = at(i + 2)
            p.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                       control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        if closed { p.closeSubpath() }
        return p
    }

    private func ellipse(_ P: (CGFloat, CGFloat) -> CGPoint, _ u: CGFloat, _ v: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGRect {
        let a = P(u - rx, v - ry), b = P(u + rx, v + ry)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    private func fillGradient(_ c: CGContext, _ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint, evenOdd: Bool = false) {
        c.saveGState(); c.addPath(path)
        if evenOdd { c.clip(using: .evenOdd) } else { c.clip() }
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
        c.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    private func glow(_ c: CGContext, _ r: CGRect, _ color: CGColor) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color, color.copy(alpha: 0)!] as CFArray, locations: nil)!
        c.drawRadialGradient(g, startCenter: CGPoint(x: r.midX, y: r.midY), startRadius: 0,
                             endCenter: CGPoint(x: r.midX, y: r.midY), endRadius: r.width / 2, options: [])
    }

    private func star(_ c: CGContext, _ at: CGPoint, _ r: CGFloat, points: Int = 5, inner: CGFloat = 0.45, rot: CGFloat = 0) {
        let p = CGMutablePath()
        for i in 0..<(points * 2) {
            let a = rot + CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(points), rr = i % 2 == 0 ? r : r * inner
            let q = CGPoint(x: at.x + cos(a) * rr, y: at.y + sin(a) * rr)
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath(); c.addPath(p); c.fillPath()
    }

    private func line(_ c: CGContext, _ pts: [CGPoint], _ color: CGColor, _ width: CGFloat) {
        guard let f = pts.first else { return }
        c.setStrokeColor(color); c.setLineWidth(width)
        c.move(to: f); pts.dropFirst().forEach { c.addLine(to: $0) }; c.strokePath()
    }

    // MARK: characters (original designs only)

    private func character(_ kind: String, _ st: State) -> CIImage {
        canvas { c, P in
            let k = K, t = st.t
            switch kind {
            case "wizard":
                // A teal pointed hat with gold stars and a moon, a star-dotted high collar, sparkles when you talk.
                let lift = 0.15 * st.brow, sway = 0.08 * sin(t * 1.3)
                let cone = smooth([P(-1.25, 1.2 + lift), P(-0.6, 2.0 + lift), P(0.35 + sway, 2.9 + lift), P(0.75 + sway, 3.1 + lift),
                                   P(0.55, 2.3 + lift), P(1.25, 1.2 + lift)], closed: true)
                fillGradient(c, cone, [rgb(0.12, 0.6, 0.62), rgb(0.03, 0.24, 0.34)], from: P(-1, 1.2), to: P(1, 3))
                c.setFillColor(rgb(0.03, 0.3, 0.38)); c.fillEllipse(in: ellipse(P, 0, 1.15 + lift, 1.95, 0.3))
                c.setFillColor(rgb(0.07, 0.45, 0.5)); c.fillEllipse(in: ellipse(P, 0, 1.2 + lift, 1.75, 0.2))
                let band = smooth([P(-1.2, 1.25 + lift), P(0, 1.33 + lift), P(1.2, 1.25 + lift), P(1.08, 1.52 + lift), P(0, 1.6 + lift), P(-1.08, 1.52 + lift)])
                c.addPath(band); c.setFillColor(rgb(0.6, 0.48, 0.9)); c.fillPath()
                let twinkle = 0.6 + 0.4 * max(st.blink, (sin(t * 3) + 1) / 2)
                c.setFillColor(rgb(1, 0.84, 0.35, twinkle))
                for (u, v, r) in [(-0.6, 1.85, 0.12), (0.1, 2.15, 0.09), (0.35, 1.75, 0.07), (-0.2, 2.45, 0.07), (0.7, 1.6, 0.06)] as [(CGFloat, CGFloat, CGFloat)] {
                    star(c, P(u + (v - 1.2) * sway, v + lift), r * k, rot: t * 0.3)
                }
                c.saveGState()
                c.addEllipse(in: ellipse(P, 0.55, 2.15 + lift, 0.17, 0.17)); c.clip()
                c.setFillColor(rgb(1, 0.86, 0.45)); c.fill(ellipse(P, 0.55, 2.15 + lift, 0.17, 0.17))
                c.setFillColor(rgb(0.06, 0.38, 0.45)); c.fillEllipse(in: ellipse(P, 0.62, 2.2 + lift, 0.15, 0.15))
                c.restoreGState()
                for side in [CGFloat(-1), 1] {
                    let wing = smooth([P(side * 0.55, -1.75), P(side * 1.4, -1.6), P(side * 2.1, -2.2), P(side * 1.9, -3.4), P(side * 0.25, -2.7)])
                    fillGradient(c, wing, [rgb(0.25, 0.18, 0.55), rgb(0.12, 0.08, 0.32)], from: P(0, -1.6), to: P(0, -3.4))
                    c.setFillColor(rgb(1, 0.84, 0.4, 0.9))
                    for i in 0..<6 { star(c, P(side * (0.8 + CGFloat(i % 3) * 0.38), -2.0 - CGFloat(i / 3) * 0.55 - CGFloat(i % 3) * 0.12), 0.06 * k) }
                }
                if st.open > 0.15 {
                    for i in 0..<7 {
                        let ph = (t * 0.9 + CGFloat(i) / 7).truncatingRemainder(dividingBy: 1)
                        let p = P(st.mouth.x + sin(CGFloat(i) * 2.3 + t * 2) * (0.2 + ph * 0.5), st.mouth.y + 0.1 + ph * 1.4)
                        c.setFillColor(rgb(1, 0.95, 0.6, st.open * (1 - ph))); star(c, p, (0.05 + 0.05 * (1 - ph)) * k, points: 4, inner: 0.3, rot: t)
                    }
                }
            case "strongman":
                // An emerald cape on the shoulders, a gold domino mask that follows the brows and blinks, a headband.
                let b = 0.12 * st.brow, flutter = 0.08 * sin(t * 4) * (0.4 + st.open)
                for side in [CGFloat(-1), 1] {
                    let cape = smooth([P(side * 0.7, -2.05), P(side * 1.6, -1.95), P(side * (2.8 + flutter), -2.8),
                                       P(side * (3.0 + flutter), -3.6), P(side * 1.0, -3.6)])
                    fillGradient(c, cape, [rgb(0.08, 0.62, 0.4), rgb(0.02, 0.3, 0.2)], from: P(0, -2), to: P(side * 3, -3.5))
                }
                c.setFillColor(rgb(1, 0.82, 0.3)); c.fillEllipse(in: ellipse(P, 0, -2.15, 0.2, 0.2))
                let band = smooth([P(-1.25, 0.95 + b), P(0, 1.1 + b), P(1.25, 0.95 + b), P(1.2, 1.22 + b), P(0, 1.38 + b), P(-1.2, 1.22 + b)])
                fillGradient(c, band, [rgb(0.1, 0.65, 0.42), rgb(0.03, 0.38, 0.25)], from: P(0, 1.4), to: P(0, 0.95))
                c.setFillColor(rgb(1, 0.85, 0.35)); star(c, P(0, 1.22 + b), 0.11 * k, points: 4, inner: 0.5)
                let mask = smooth([P(-1.2, 0.05), P(-0.95, 0.4 + b), P(-0.3, 0.33 + b * 0.8), P(0, 0.2), P(0.3, 0.33 + b * 0.8),
                                   P(0.95, 0.4 + b), P(1.2, 0.05), P(0.85, -0.36), P(0.3, -0.28), P(0, -0.12), P(-0.3, -0.28), P(-0.85, -0.36)])
                mask.addEllipse(in: ellipse(P, -0.5, 0, 0.28, max(0.03, 0.18 * (1 - st.blinkL * 0.85))))
                mask.addEllipse(in: ellipse(P, 0.5, 0, 0.28, max(0.03, 0.18 * (1 - st.blinkR * 0.85))))
                fillGradient(c, mask, [rgb(1, 0.86, 0.4), rgb(0.78, 0.55, 0.12)], from: P(0, 0.4), to: P(0, -0.35), evenOdd: true)
                c.addPath(mask); c.setStrokeColor(rgb(0.45, 0.3, 0.05, 0.8)); c.setLineWidth(2); c.strokePath()
            case "techsuit":
                // A white and teal helmet frame with light lines; the chin guard opens when you talk.
                let teal = rgb(0.18, 0.92, 0.85), pulse = 0.55 + 0.45 * (sin(t * 3) + 1) / 2
                let shell = CGMutablePath()
                shell.addEllipse(in: ellipse(P, 0, -0.2, 1.8, 2.3)); shell.addEllipse(in: ellipse(P, 0, -0.2, 1.24, 1.68))
                fillGradient(c, shell, [rgb(0.96, 0.98, 1), rgb(0.6, 0.66, 0.74)], from: P(-1.5, 2), to: P(1.5, -2.4), evenOdd: true)
                c.setStrokeColor(teal.copy(alpha: 0.5 + 0.5 * (1 - st.blink))!); c.setLineWidth(0.05 * k)
                c.strokeEllipse(in: ellipse(P, 0, -0.2, 1.3, 1.74))
                for side in [CGFloat(-1), 1] {
                    let r = ellipse(P, side * 1.72, -0.2, 0.36, 0.36)
                    c.setFillColor(rgb(0.85, 0.88, 0.92)); c.fillEllipse(in: r)
                    glow(c, ellipse(P, side * 1.72, -0.2, 0.3, 0.3), teal.copy(alpha: pulse * (0.5 + st.open * 0.5))!)
                    line(c, [P(side * 0.25, 1.05 + 0.12 * st.brow), P(side * 0.9, 0.95 + 0.15 * st.brow)], teal, 0.07 * k)
                }
                let drop = st.open * 0.38
                let chin = CGPath(roundedRect: ellipse(P, 0, -2.0 - drop, 0.8, 0.25), cornerWidth: 0.2 * k, cornerHeight: 0.2 * k, transform: nil)
                fillGradient(c, chin, [rgb(0.95, 0.97, 1), rgb(0.62, 0.68, 0.76)], from: P(0, -1.75 - drop), to: P(0, -2.25 - drop))
                line(c, [P(-0.5, -2.0 - drop), P(0.5, -2.0 - drop)], teal, 0.05 * k)
            case "fox":
                // A silver-lavender speedy fox: tall ears that perk up with the brows, cheek tufts, speed lines.
                let perk = 0.15 * st.brow
                for side in [CGFloat(-1), 1] {
                    let ear = smooth([P(side * 1.3, 0.95), P(side * (1.2 - perk), 2.6 + perk), P(side * 0.35, 1.5)])
                    fillGradient(c, ear, [rgb(0.88, 0.88, 0.96), rgb(0.6, 0.57, 0.75)], from: P(0, 2.6), to: P(0, 1))
                    let inner = smooth([P(side * 1.12, 1.15), P(side * (1.12 - perk), 2.25 + perk), P(side * 0.6, 1.5)])
                    c.addPath(inner); c.setFillColor(rgb(0.66, 0.5, 0.9)); c.fillPath()
                    let tuft = smooth([P(side * 1.05, -0.45), P(side * 1.75, -0.7), P(side * 1.45, -0.95), P(side * 1.8, -1.2),
                                       P(side * 1.35, -1.35), P(side * 1.0, -1.25)])
                    fillGradient(c, tuft, [rgb(0.97, 0.97, 1, 0.95), rgb(0.78, 0.76, 0.9, 0.95)], from: P(side * 1, -0.5), to: P(side * 1.8, -1.3))
                }
                let n = st.nose
                c.setFillColor(rgb(0.22, 0.16, 0.32)); c.fillEllipse(in: ellipse(P, n.x, n.y + 0.06, 0.16, 0.11))
                c.setFillColor(rgb(1, 1, 1, 0.7)); c.fillEllipse(in: ellipse(P, n.x - 0.05, n.y + 0.1, 0.04, 0.025))
                let speed = 0.35 + st.open * 0.65
                for i in 0..<6 {
                    let v = -1.6 + CGFloat(i) * 0.55, ph = (t * 2.5 + CGFloat(i) * 0.37).truncatingRemainder(dividingBy: 1)
                    let x0 = -2.95 + ph * 0.6
                    line(c, [P(x0, v), P(x0 + 0.7 + CGFloat(i % 2) * 0.3, v)], rgb(0.72, 0.62, 1, speed * (1 - ph)), 0.05 * k)
                }
            case "mechanic":
                // Goggles on the forehead that lift with the brows, a teal bandana and work smudges.
                let lift = 0.12 * st.brow
                line(c, [P(-1.4, 0.95 + lift), P(0, 1.05 + lift), P(1.4, 0.95 + lift)], rgb(0.25, 0.22, 0.2), 0.2 * k)
                for side in [CGFloat(-1), 1] {
                    let r = ellipse(P, side * 0.48, 1.05 + lift, 0.34, 0.34)
                    c.setFillColor(rgb(0.42, 0.45, 0.5)); c.fillEllipse(in: r)
                    c.saveGState(); c.addEllipse(in: ellipse(P, side * 0.48, 1.05 + lift, 0.26, 0.26)); c.clip()
                    fillGradient(c, CGPath(rect: r, transform: nil), [rgb(0.45, 0.85, 0.9), rgb(0.08, 0.35, 0.45)], from: P(0, 1.35), to: P(0, 0.8))
                    c.restoreGState()
                    c.setFillColor(rgb(1, 1, 1, 0.55 + 0.4 * st.blink)); c.fillEllipse(in: ellipse(P, side * 0.48 - 0.1, 1.15 + lift, 0.07, 0.05))
                }
                let scarf = smooth([P(-1.35, -1.85), P(0, -2.05), P(1.35, -1.85), P(0.4, -2.9), P(0, -3.1), P(-0.4, -2.9)])
                fillGradient(c, scarf, [rgb(0.12, 0.62, 0.64), rgb(0.04, 0.38, 0.42)], from: P(0, -1.8), to: P(0, -3.1))
                c.setFillColor(rgb(1, 1, 1, 0.75))
                for (u, v) in [(-0.7, -2.1), (-0.25, -2.35), (0.25, -2.35), (0.7, -2.1), (0, -2.7), (-0.35, -2.75), (0.35, -2.75)] as [(CGFloat, CGFloat)] {
                    c.fillEllipse(in: ellipse(P, u, v, 0.04, 0.04))
                }
                c.setFillColor(rgb(0.04, 0.38, 0.42)); c.fillEllipse(in: ellipse(P, 1.15, -1.9, 0.18, 0.13))
                for (u, v, r) in [(-0.95, -0.85, 0.22), (0.85, -1.0, 0.15), (-0.35, 0.65, 0.12)] as [(CGFloat, CGFloat, CGFloat)] {
                    glow(c, ellipse(P, u, v, r, r), rgb(0.15, 0.13, 0.12, 0.38))
                }
            case "bughero":
                // An iridescent teal-green beetle helmet with curly spring antennae and goggle rims.
                let dome = smooth([P(-1.35, 0.7), P(-1.2, 1.7), P(-0.6, 2.3), P(0, 2.45), P(0.6, 2.3), P(1.2, 1.7), P(1.35, 0.7),
                                   P(0.9, 0.95), P(0, 0.85), P(-0.9, 0.95)])
                fillGradient(c, dome, [rgb(0.12, 0.78, 0.66), rgb(0.22, 0.6, 0.22), rgb(0.42, 0.28, 0.7)], from: P(-1.3, 2.3), to: P(1.3, 0.7))
                c.saveGState(); c.addPath(dome); c.clip()
                glow(c, ellipse(P, -0.45, 1.9, 0.55, 0.3), rgb(1, 1, 1, 0.45))
                c.restoreGState()
                line(c, [P(0, 0.88), P(0, 2.43)], rgb(0.04, 0.22, 0.16, 0.8), 0.05 * k)
                for side in [CGFloat(-1), 1] {
                    let blink = side < 0 ? st.blinkL : st.blinkR
                    c.setStrokeColor(rgb(0.05, 0.28, 0.17)); c.setLineWidth(0.09 * k)
                    c.strokeEllipse(in: ellipse(P, side * 0.5, 0, 0.36, 0.27))
                    glow(c, ellipse(P, side * 0.5, 0.27, 0.12, 0.12), rgb(0.4, 1, 0.8, 0.3 + 0.6 * blink))
                    // Spring antenna: a coil that bounces when you talk or raise your brows.
                    let base = CGPoint(x: side * 0.35, y: 2.35)
                    let bounce = 0.18 * sin(t * 5 + side) * (0.3 + st.open + abs(st.brow))
                    var pts: [CGPoint] = []
                    for i in 0...40 {
                        let s = CGFloat(i) / 40
                        let dir = CGPoint(x: side * 0.45 + bounce * s, y: 1.0)
                        let coil = sin(s * 6 * .pi) * 0.1
                        pts.append(P(base.x + dir.x * s + coil, base.y + dir.y * s + 0.04 * cos(s * 6 * .pi)))
                    }
                    line(c, pts, rgb(0.08, 0.4, 0.3), 0.045 * k)
                    let tip = pts.last!
                    glow(c, CGRect(x: tip.x - 0.2 * k, y: tip.y - 0.2 * k, width: 0.4 * k, height: 0.4 * k), rgb(0.4, 1, 0.75, 0.6))
                    c.setFillColor(rgb(0.15, 0.8, 0.6)); c.fillEllipse(in: CGRect(x: tip.x - 0.09 * k, y: tip.y - 0.09 * k, width: 0.18 * k, height: 0.18 * k))
                }
            default: break
            }
        }
    }

    // MARK: try-on: hair

    private func hairRGB(_ name: String) -> (CGFloat, CGFloat, CGFloat) {
        switch name {
        case "black": return (0.08, 0.07, 0.07)
        case "blonde": return (0.85, 0.7, 0.42)
        case "auburn": return (0.55, 0.24, 0.12)
        case "silver": return (0.8, 0.8, 0.84)
        case "teal": return (0.1, 0.6, 0.6)
        case "pink": return (0.95, 0.52, 0.72)
        default: return (0.36, 0.22, 0.12)
        }
    }

    private func hair(_ style: String, _ color: String) -> CIImage {
        let key = "hair-\(style)-\(color)"
        if let c = cache[key] { return c }
        let (r, g, b) = hairRGB(color)
        let img = canvas { c, P in
            let base = rgb(r, g, b), light = rgb(min(1, r * 1.35 + 0.08), min(1, g * 1.35 + 0.08), min(1, b * 1.35 + 0.08))
            let dark = rgb(r * 0.55, g * 0.55, b * 0.55)
            let buzzPath = smooth([P(-1.22, 0.4), P(-1.2, 1.3), P(-0.7, 1.95), P(0, 2.1), P(0.7, 1.95), P(1.2, 1.3), P(1.22, 0.4),
                                   P(1.05, 0.55), P(0.8, 1.05), P(0, 1.25), P(-0.8, 1.05), P(-1.05, 0.55)])
            func cap(long: CGFloat, wide: CGFloat) -> CGMutablePath {
                smooth([P(-wide, long), P(-1.55, 0.3), P(-1.3, 1.5), P(-0.7, 2.15), P(0, 2.3), P(0.7, 2.15), P(1.3, 1.5), P(1.55, 0.3),
                        P(wide, long), P(1.15, long + 0.05), P(1.15, 0.3), P(0.9, 1.0), P(0.5, 0.75), P(0, 0.8), P(-0.5, 0.75),
                        P(-0.9, 1.0), P(-1.15, 0.3), P(-1.15, long + 0.05)])
            }
            var path: CGPath
            switch style {
            case "buzz", "mohawk": path = buzzPath
            case "long": path = cap(long: -3.3, wide: 1.75)
            case "afro":
                let p = CGMutablePath()
                for i in 0..<26 {
                    let a = CGFloat(i) / 26 * 2 * .pi
                    p.addEllipse(in: ellipse(P, cos(a) * 1.75, 1.0 + sin(a) * 1.6, 0.55, 0.55))
                }
                p.addEllipse(in: ellipse(P, 0, 1.0, 1.8, 1.6))
                path = p
            default: path = cap(long: -1.3, wide: 1.5)   // bob, curls
            }
            c.saveGState()
            c.addPath(path); c.clip()
            c.setFillColor(style == "mohawk" ? base.copy(alpha: 0.45)! : (style == "buzz" ? base.copy(alpha: 0.8)! : base))
            c.fill(CGRect(x: 0, y: 0, width: W, height: H))
            // Strands: short lines in lighter and darker shades, the same every frame.
            var x: UInt64 = 0x9E3779B97F4A7C15
            func rnd() -> CGFloat { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return CGFloat(x % 10_000) / 10_000 }
            c.setLineCap(.round)
            for i in 0..<(style == "buzz" ? 300 : 700) {
                let p = CGPoint(x: rnd() * CGFloat(W), y: rnd() * CGFloat(H))
                let len = (style == "buzz" ? 3 : 10) + rnd() * (style == "afro" || style == "curls" ? 8 : 22)
                let ang = -CGFloat.pi / 2 + (p.x - CGFloat(W) / 2) / CGFloat(W) * 1.2 + (rnd() - 0.5) * (style == "afro" ? 3 : 0.5)
                c.setStrokeColor((i % 2 == 0 ? light : dark).copy(alpha: 0.25 + rnd() * 0.3)!)
                c.setLineWidth(1 + rnd() * 1.5)
                c.move(to: p); c.addLine(to: CGPoint(x: p.x + cos(ang) * len, y: p.y + sin(ang) * len)); c.strokePath()
            }
            c.restoreGState()
            if style == "afro" {
                // Clear the face so the hair sits around it.
                c.setBlendMode(.clear); c.fillEllipse(in: ellipse(P, 0, -0.45, 1.12, 1.62)); c.setBlendMode(.normal)
            }
            if style == "curls" {
                for i in 0..<34 {
                    let a = CGFloat(i) / 34 * 2 * .pi, u = cos(a) * 1.45, v = 0.5 + sin(a) * 1.8
                    guard v > -1.3, !(abs(u) < 1.1 && v < 1.0) else { continue }
                    c.setStrokeColor(light.copy(alpha: 0.7)!); c.setLineWidth(3)
                    c.strokeEllipse(in: ellipse(P, u, v, 0.18, 0.18))
                }
            }
            if style == "mohawk" {
                var pts: [CGPoint] = [P(-0.28, 1.2)]
                for i in 0..<7 {
                    let u = -0.28 + CGFloat(i) * 0.09
                    pts.append(P(u + 0.02, 2.2 + CGFloat(i % 3) * 0.25 + 0.4)); pts.append(P(u + 0.07, 2.05))
                }
                pts.append(P(0.32, 1.2))
                let crest = CGMutablePath(); crest.addLines(between: pts); crest.closeSubpath()
                fillGradient(c, crest, [light, base, dark], from: P(0, 2.9), to: P(0, 1.2))
            }
        }
        cache[key] = img
        return img
    }

    // MARK: try-on: clothes

    private func outfit(_ img: CIImage, _ f: FaceInfo, _ kind: String, mask: CIImage?, ext: CGRect) -> CIImage {
        let key = "outfit-\(kind)"
        let art: CIImage
        if let c = cache[key] { art = c } else {
            art = canvas(body: true) { c, P in
                let k = KB
                let body = smooth([P(-0.6, -1.75), P(-1.4, -2.3), P(-2.7, -2.9), P(-3.1, -4.2), P(-3.1, -9), P(3.1, -9), P(3.1, -4.2),
                                   P(2.7, -2.9), P(1.4, -2.3), P(0.6, -1.75), P(0, -2.2)])
                switch kind {
                case "suit":
                    fillGradient(c, body, [rgb(0.14, 0.17, 0.28), rgb(0.06, 0.08, 0.15)], from: P(0, -2), to: P(0, -9))
                    let shirt = smooth([P(-0.6, -1.85), P(0, -2.1), P(0.6, -1.85), P(0.1, -4.4), P(-0.1, -4.4)])
                    c.addPath(shirt); c.setFillColor(rgb(0.96, 0.96, 0.97)); c.fillPath()
                    let tie = CGMutablePath(); tie.addLines(between: [P(-0.14, -2.1), P(0.14, -2.1), P(0.22, -4.6), P(0, -5), P(-0.22, -4.6)]); tie.closeSubpath()
                    fillGradient(c, tie, [rgb(0.1, 0.6, 0.6), rgb(0.04, 0.38, 0.4)], from: P(0, -2), to: P(0, -5))
                    for side in [CGFloat(-1), 1] {
                        let lapel = CGMutablePath(); lapel.addLines(between: [P(side * 0.62, -1.85), P(side * 1.25, -2.4), P(side * 0.85, -2.9), P(side * 1.0, -3.2), P(side * 0.12, -4.5)])
                        lapel.closeSubpath(); c.addPath(lapel); c.setFillColor(rgb(0.09, 0.11, 0.2)); c.fillPath()
                    }
                    c.setFillColor(rgb(0.3, 0.32, 0.4))
                    for v in [-5.6, -6.6] as [CGFloat] { c.fillEllipse(in: ellipse(P, 0.25, v, 0.08, 0.08)) }
                case "hoodie":
                    fillGradient(c, body, [rgb(0.48, 0.45, 0.58), rgb(0.3, 0.28, 0.38)], from: P(0, -2), to: P(0, -9))
                    let hood = smooth([P(-1.35, -1.6), P(-0.9, -2.45), P(0, -2.6), P(0.9, -2.45), P(1.35, -1.6), P(0.7, -2.1), P(0, -2.25), P(-0.7, -2.1)])
                    fillGradient(c, hood, [rgb(0.56, 0.53, 0.66), rgb(0.36, 0.34, 0.45)], from: P(0, -1.6), to: P(0, -2.6))
                    for side in [CGFloat(-1), 1] {
                        line(c, [P(side * 0.3, -2.3), P(side * 0.35, -3.6)], rgb(0.95, 0.95, 0.97), 0.05 * k)
                        c.setFillColor(rgb(0.95, 0.95, 0.97)); c.fillEllipse(in: ellipse(P, side * 0.35, -3.65, 0.06, 0.09))
                    }
                    let pocket = smooth([P(-1.6, -6.2), P(1.6, -6.2), P(2.0, -8), P(-2.0, -8)])
                    c.addPath(pocket); c.setStrokeColor(rgb(0.25, 0.23, 0.32, 0.7)); c.setLineWidth(0.04 * k); c.strokePath()
                case "sweater":
                    fillGradient(c, body, [rgb(0.92, 0.87, 0.76), rgb(0.76, 0.7, 0.58)], from: P(0, -2), to: P(0, -9))
                    c.saveGState(); c.addPath(body); c.clip()
                    for i in -8...8 {
                        let u = CGFloat(i) * 0.38
                        var pts: [CGPoint] = []
                        for j in 0...30 { let v = -2 - CGFloat(j) * 0.24; pts.append(P(u + 0.06 * sin(CGFloat(j) * 1.6), v)) }
                        line(c, pts, rgb(0.62, 0.56, 0.44, 0.45), 0.05 * k)
                    }
                    c.restoreGState()
                    line(c, [P(-0.65, -1.85), P(0, -2.3), P(0.65, -1.85)], rgb(0.7, 0.64, 0.52), 0.22 * k)
                default: // tee
                    fillGradient(c, body, [rgb(0.25, 0.5, 0.6), rgb(0.14, 0.32, 0.42)], from: P(0, -2), to: P(0, -9))
                    line(c, [P(-0.6, -1.8), P(0, -2.25), P(0.6, -1.8)], rgb(0.16, 0.36, 0.46), 0.14 * k)
                    for side in [CGFloat(-1), 1] {
                        line(c, [P(side * 2.35, -2.75), P(side * 2.5, -4.6)], rgb(0.12, 0.3, 0.38, 0.6), 0.03 * k)
                    }
                }
            }
            cache[key] = art
        }
        let dressed = place(img, art, f, body: true)
        guard let m = mask else { return dressed }
        // Only on the person: the person mask keeps the clothes off the background.
        return dressed.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: m])
    }

    // MARK: try-on: skin tone and the cosmetic skin view

    /// A soft oval over the face, `strength` at the middle fading to 0 at the edge.
    private func faceMask(_ f: FaceInfo, ext: CGRect, strength: CGFloat) -> CIImage {
        let g = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: 0, y: 0), "inputRadius0": 55, "inputRadius1": 100,
            "inputColor0": CIColor(red: strength, green: strength, blue: strength), "inputColor1": CIColor.black])!.outputImage!
        let c = f.at(0, -0.55)
        return g.transformed(by: CGAffineTransform(scaleX: 1.3 * f.unit / 100, y: 1.85 * f.unit / 100)
            .concatenating(CGAffineTransform(rotationAngle: f.angle))
            .concatenating(CGAffineTransform(translationX: c.x, y: c.y))).cropped(to: ext)
    }

    private func tone(_ img: CIImage, _ f: FaceInfo, _ kind: String, ext: CGRect) -> CIImage {
        let m: (CGFloat, CGFloat, CGFloat, CGFloat)
        switch kind {
        case "porcelain": m = (1.04, 1.04, 1.07, 0.04)
        case "warm": m = (1.08, 1.0, 0.9, 0)
        case "olive": m = (0.98, 1.03, 0.88, 0)
        case "tan": m = (0.98, 0.9, 0.78, 0)
        case "deep": m = (0.8, 0.7, 0.62, 0)
        default: m = (1.06, 1.04, 1.0, 0.05)   // glow
        }
        let toned = img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: m.0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: m.1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: m.2, w: 0), "inputBiasVector": CIVector(x: m.3, y: m.3, z: m.3, w: 0)])
        return toned.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img,
                                                                     kCIInputMaskImageKey: faceMask(f, ext: ext, strength: 0.75)])
    }

    private func skinView(_ img: CIImage, _ f: FaceInfo, _ kind: String, ext: CGRect) -> CIImage {
        let blurred = img.clampedToExtent().applyingGaussianBlur(sigma: Double(f.unit * 0.035)).cropped(to: ext)
        if kind == "even" {
            // Soft-focus preview: what the skin looks like with a little evening out.
            return blurred.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img,
                                                                          kCIInputMaskImageKey: faceMask(f, ext: ext, strength: 0.6)])
        }
        // Texture map: fine detail (pores, lines, dry patches) glows teal; smooth areas stay dark.
        let detail = img.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: blurred])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 3, y: 3, z: 3, w: 0), "inputGVector": CIVector(x: 3, y: 3, z: 3, w: 0),
                "inputBVector": CIVector(x: 3, y: 3, z: 3, w: 0)])
            .applyingFilter("CIFalseColor", parameters: ["inputColor0": CIColor(red: 0.02, green: 0.04, blue: 0.08),
                                                         "inputColor1": CIColor(red: 0.3, green: 1, blue: 0.9)])
        let view = detail.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img.applyingFilter(
            "CIColorControls", parameters: [kCIInputSaturationKey: 0.3, kCIInputBrightnessKey: -0.15])])
        return view.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img,
                                                                   kCIInputMaskImageKey: faceMask(f, ext: ext, strength: 1)])
    }
}
