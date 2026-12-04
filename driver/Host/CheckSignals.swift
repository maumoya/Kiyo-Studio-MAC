// Kiyo Studio CHECK: heuristic signs that the other person's video in a call may be generated or face-swapped.
// OS frameworks only (Vision, Accelerate, CoreVideo); no outside model. Each frame is read in memory and
// dropped: nothing is saved or sent. A heuristic, never proof: call apps compress and filter video.
import Foundation
import Vision
import Accelerate
import CoreVideo

struct CheckSignal: Identifiable, Equatable {
    let id: String
    let name: String
    var suspicion: Double   // 0 looks natural … 1 suspicious
    var ready: Bool
    var detail: String
    var weight: Double
}

struct CheckResult: Equatable {
    var score: Double?      // 0…100, nil until enough signals are ready
    var signals: [CheckSignal] = []
    var faces = 0
    var faceWidth = 0.0     // share of the frame width, for the bench
    var verdict: String {
        guard let s = score else { return faces == 0 ? "No face in the window" : "Collecting… keep the call running" }
        return s < 30 ? "Looks real" : s < 60 ? "Unclear: some signs of editing" : "Several signs of a generated or swapped face"
    }
}

/// Time-stamped values, kept for a limited window.
struct Series {
    var t: [Double] = []
    var v: [Double] = []
    mutating func add(_ time: Double, _ x: Double, keep: Double) {
        t.append(time); v.append(x)
        let cut = t.firstIndex { $0 >= time - keep } ?? t.count
        if cut > 0 { t.removeFirst(cut); v.removeFirst(cut) }
    }
    var span: Double { (t.last ?? 0) - (t.first ?? 0) }
    func median(last: Double) -> Double? {
        guard let end = t.last else { return nil }
        let xs = zip(t, v).filter { $0.0 >= end - last }.map(\.1).sorted()
        return xs.isEmpty ? nil : xs[xs.count / 2]
    }
}

/// BGRA pixel reads from a locked buffer.
struct Pixels {
    let base: UnsafePointer<UInt8>
    let w: Int, h: Int, row: Int

    @inline(__always) func luma(_ x: Int, _ y: Int) -> Float {
        let p = base + min(max(y, 0), h - 1) * row + min(max(x, 0), w - 1) * 4
        return 0.114 * Float(p[0]) + 0.587 * Float(p[1]) + 0.299 * Float(p[2])
    }

    func inside(_ r: CGRect) -> Bool { r.minX >= 0 && r.minY >= 0 && r.maxX <= CGFloat(w) && r.maxY <= CGFloat(h) && r.width >= 8 && r.height >= 8 }

    /// Mean R, G, B of a rectangle, sampled on a grid of at most ~24×24 points.
    func meanRGB(_ r: CGRect) -> SIMD3<Double>? {
        let c = r.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard c.width >= 4, c.height >= 4 else { return nil }
        let sx = max(1, Int(c.width) / 24), sy = max(1, Int(c.height) / 24)
        var s = SIMD3<Double>(0, 0, 0); var n = 0.0
        var y = Int(c.minY)
        while y < Int(c.maxY) {
            var x = Int(c.minX)
            while x < Int(c.maxX) {
                let p = base + y * row + x * 4
                s += SIMD3(Double(p[2]), Double(p[1]), Double(p[0])); n += 1
                x += sx
            }
            y += sy
        }
        return n > 0 ? s / n : nil
    }

    /// Native-resolution luma of the centre of a rectangle, at most `maxSide` square (no resampling: keeps noise).
    func patch(_ r: CGRect, maxSide: Int = 96) -> (d: [Float], w: Int, h: Int)? {
        let c = r.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        let pw = min(Int(c.width), maxSide) & ~7, ph = min(Int(c.height), maxSide) & ~7
        guard pw >= 16, ph >= 16 else { return nil }
        let x0 = Int(c.midX) - pw / 2, y0 = Int(c.midY) - ph / 2
        var d = [Float](repeating: 0, count: pw * ph)
        for y in 0..<ph { for x in 0..<pw { d[y * pw + x] = luma(x0 + x, y0 + y) } }
        return (d, pw, ph)
    }
}

/// Noise level (median absolute Laplacian) and the share of 8×8 DCT energy in high frequencies.
enum Texture {
    static let dct: [Float] = (0..<64).map { i in
        let u = i / 8, x = i % 8
        return Float((u == 0 ? sqrt(1.0 / 8) : sqrt(2.0 / 8)) * cos(Double((2 * x + 1) * u) * .pi / 16))
    }

    static func noise(_ p: (d: [Float], w: Int, h: Int)) -> Double {
        var a: [Float] = []; a.reserveCapacity(p.w * p.h)
        for y in 1..<(p.h - 1) { for x in 1..<(p.w - 1) {
            let i = y * p.w + x
            a.append(abs(4 * p.d[i] - p.d[i - 1] - p.d[i + 1] - p.d[i - p.w] - p.d[i + p.w]))
        } }
        a.sort()
        return Double(a[a.count / 2])
    }

    static func highDCT(_ p: (d: [Float], w: Int, h: Int)) -> Double {
        var hi = 0.0, ac = 0.0
        var blk = [Float](repeating: 0, count: 64), tmp = [Float](repeating: 0, count: 64), out = [Float](repeating: 0, count: 64)
        var dctT = [Float](repeating: 0, count: 64)
        vDSP_mtrans(dct, 1, &dctT, 1, 8, 8)
        for by in stride(from: 0, to: p.h - 7, by: 8) { for bx in stride(from: 0, to: p.w - 7, by: 8) {
            for y in 0..<8 { for x in 0..<8 { blk[y * 8 + x] = p.d[(by + y) * p.w + bx + x] } }
            vDSP_mmul(dct, 1, blk, 1, &tmp, 1, 8, 8, 8)      // C·B
            vDSP_mmul(tmp, 1, dctT, 1, &out, 1, 8, 8, 8)     // C·B·Cᵀ
            for i in 1..<64 {
                let e = Double(out[i] * out[i]); ac += e
                if i / 8 + i % 8 >= 6 { hi += e }
            }
        } }
        return ac > 1 ? hi / ac : 0
    }
}

/// Remote-photoplethysmography: the pulse seen as tiny skin colour changes (CHROM method).
enum Pulse {
    static let fs = 15.0

    /// Returns beats per minute and an SNR in dB (pulse peak and its harmonic vs. the rest of 0.5–4 Hz).
    static func estimate(_ t: [Double], _ c: [SIMD3<Double>]) -> (bpm: Double, snr: Double)? {
        guard let t0 = t.first, let t1 = t.last, t1 - t0 >= 6, c.count >= 45 else { return nil }
        let n = Int((t1 - t0) * fs)
        var r = [Double](repeating: 0, count: n), g = r, b = r
        var j = 0
        for i in 0..<n {
            let tt = t0 + Double(i) / fs
            while j + 2 < t.count && t[j + 1] < tt { j += 1 }
            let a = min(1, max(0, (tt - t[j]) / max(1e-6, t[j + 1] - t[j])))
            let v = c[j] * (1 - a) + c[j + 1] * a
            r[i] = v.x; g[i] = v.y; b[i] = v.z
        }
        // CHROM in 1.6 s windows, half overlap, added back together: each window gets its own colour balance,
        // so head movement, a smile or auto-exposure in one moment does not swamp the whole 12 s.
        let L = Int(fs * 1.6), hop = L / 2
        guard n >= 2 * L else { return nil }
        let wl = vDSP.window(ofType: Double.self, usingSequence: .hanningDenormalized, count: L, isHalfWindow: false)
        var s = [Double](repeating: 0, count: n)
        var st = 0
        while st + L <= n {
            var rr = Array(r[st..<st + L]), gg = Array(g[st..<st + L]), bb = Array(b[st..<st + L])
            let mr = vDSP.mean(rr), mg = vDSP.mean(gg), mb = vDSP.mean(bb)
            if mr > 1e-6 && mg > 1e-6 && mb > 1e-6 {
                rr = vDSP.divide(rr, mr); gg = vDSP.divide(gg, mg); bb = vDSP.divide(bb, mb)
                let X = vDSP.subtract(vDSP.multiply(3, rr), vDSP.multiply(2, gg))
                let Y = vDSP.add(vDSP.add(vDSP.multiply(1.5, rr), gg), vDSP.multiply(-1.5, bb))
                let sy = std(Y)
                if sy > 1e-9 {
                    var w = vDSP.subtract(X, vDSP.multiply(std(X) / sy, Y))
                    w = vDSP.add(-vDSP.mean(w), w)
                    w = vDSP.multiply(w, wl)
                    for i in 0..<L { s[st + i] += w[i] }
                }
            }
            st += hop
        }
        highPass(&s)
        let hann = vDSP.window(ofType: Double.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        s = vDSP.multiply(s, hann)
        let freqs = Array(stride(from: 0.5, through: 4.0, by: 0.05))
        let ts = (0..<n).map { Double($0) / fs }
        let p: [Double] = freqs.map { f in
            let w = 2 * Double.pi * f
            let cs = vDSP.dot(s, ts.map { cos(w * $0) }), sn = vDSP.dot(s, ts.map { sin(w * $0) })
            return cs * cs + sn * sn
        }
        let band = freqs.indices.filter { freqs[$0] >= 0.7 && freqs[$0] <= 3.0 }
        guard let best = band.max(by: { p[$0] < p[$1] }) else { return nil }
        let f0 = freqs[best]
        var sig = 0.0, noise = 0.0
        for (i, f) in freqs.enumerated() {
            if abs(f - f0) <= 0.1 || abs(f - 2 * f0) <= 0.1 { sig += p[i] } else { noise += p[i] }
        }
        guard noise > 0, sig > 0 else { return nil }
        return (f0 * 60, 10 * log10(sig / noise))
    }

    /// Removes slow drift (lighting, movement) under ~0.6 Hz with a 1.6 s moving average.
    static func highPass(_ x: inout [Double]) {
        let k = Int(fs * 1.6), n = x.count
        guard n > k else { return }
        var cum = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { cum[i + 1] = cum[i] + x[i] }
        x = (0..<n).map { i in
            let a = max(0, i - k / 2), b = min(n, i + k / 2 + 1)
            return x[i] - (cum[b] - cum[a]) / Double(b - a)
        }
    }

    static func std(_ x: [Double]) -> Double {
        let m = vDSP.mean(x)
        return sqrt(vDSP.meanSquare(vDSP.add(-m, x)))
    }
}

/// The analyzer: give it frames, read back a score with reasons.
final class CheckAnalyzer {
    private let request: VNDetectFaceLandmarksRequest = {
        let r = VNDetectFaceLandmarksRequest()
        r.revision = VNDetectFaceLandmarksRequestRevision3
        return r
    }()
    private var pulseT: [Double] = []
    private var forehead: [SIMD3<Double>] = [], cheeks: [SIMD3<Double>] = []
    private var ear = Series(), blinks: [Double] = [], closed = false, blinkStart = 0.0
    private var prev: [[CGPoint]] = [], prevT = 0.0
    private var jitter = Series(), seam = Series(), noise = Series(), dctS = Series(), light = Series()
    private var firstFace = 0.0, lastFace = 0.0, faceFrames = 0
    private(set) var result = CheckResult()

    func reset() { self.init_() }
    private func init_() {
        pulseT = []; forehead = []; cheeks = []; ear = Series(); blinks = []; closed = false
        prev = []; jitter = Series(); seam = Series(); noise = Series(); dctS = Series(); light = Series()
        firstFace = 0; lastFace = 0; faceFrames = 0; result = CheckResult()
    }

    @discardableResult
    func process(_ pb: CVPixelBuffer, time: Double) -> CheckResult {
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, options: [:])
        try? handler.perform([request])
        let faces = request.results ?? []
        result.faces = faces.count
        guard let face = faces.max(by: { $0.boundingBox.width < $1.boundingBox.width }),
              let lm = face.landmarks else {
            if time - lastFace > 2 { result.score = nil }   // a missed frame or two keeps the score; a real gap clears it
            return result
        }
        result.faceWidth = Double(face.boundingBox.width)
        if time - lastFace > 2 { init_(); result.faces = faces.count }   // a new person or a gap: start over
        if firstFace == 0 { firstFace = time }
        lastFace = time; faceFrames += 1

        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return result }
        let px = Pixels(base: base.assumingMemoryBound(to: UInt8.self), w: CVPixelBufferGetWidth(pb),
                        h: CVPixelBufferGetHeight(pb), row: CVPixelBufferGetBytesPerRow(pb))
        let size = CGSize(width: px.w, height: px.h)
        func pts(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            (r?.pointsInImage(imageSize: size) ?? []).map { CGPoint(x: $0.x, y: size.height - $0.y) }   // top-left origin
        }
        let fb = CGRect(x: face.boundingBox.minX * size.width, y: (1 - face.boundingBox.maxY) * size.height,
                        width: face.boundingBox.width * size.width, height: face.boundingBox.height * size.height)
        let le = pts(lm.leftEye), re = pts(lm.rightEye), lb = pts(lm.leftEyebrow), rb = pts(lm.rightEyebrow)
        let contour = pts(lm.faceContour), all = pts(lm.allPoints), lips = pts(lm.outerLips)
        guard le.count >= 6, re.count >= 6, lb.count >= 3, rb.count >= 3, contour.count >= 7, all.count > 20 else { return result }
        let w = fb.width, h = fb.height
        let lc = centre(le), rc = centre(re), eyeMid = CGPoint(x: (lc.x + rc.x) / 2, y: (lc.y + rc.y) / 2)
        let iod = max(1, hypot(rc.x - lc.x, rc.y - lc.y))
        let browTop = (lb + rb).map(\.y).min() ?? fb.minY
        let eyeLow = (le + re).map(\.y).max() ?? eyeMid.y
        let mouthY = lips.isEmpty ? fb.minY + 0.8 * h : centre(lips).y

        // 1. Pulse: forehead and cheeks.
        let fr = CGRect(x: eyeMid.x - 0.2 * w, y: browTop - 0.17 * h, width: 0.4 * w, height: 0.13 * h)
        let lcr = CGRect(x: lc.x - 0.1 * w, y: eyeLow + 0.06 * h, width: 0.2 * w, height: 0.14 * h)
        let rcr = CGRect(x: rc.x - 0.1 * w, y: eyeLow + 0.06 * h, width: 0.2 * w, height: 0.14 * h)
        if let f = px.meanRGB(fr), let a = px.meanRGB(lcr), let b = px.meanRGB(rcr) {
            pulseT.append(time); forehead.append(f); cheeks.append((a + b) / 2)
            if let cut = pulseT.firstIndex(where: { $0 >= time - 12 }), cut > 0 {
                pulseT.removeFirst(cut); forehead.removeFirst(cut); cheeks.removeFirst(cut)
            }
        }

        // 2. Blinks: eye opening relative to its recent typical value.
        let open = (aspect(le) + aspect(re)) / 2
        ear.add(time, open, keep: 60)
        if let typical = ear.median(last: 10) {
            if !closed && open < 0.6 * typical { closed = true; blinkStart = time }
            else if closed && open > 0.8 * typical {
                closed = false
                if time - blinkStart < 0.6 { blinks.append(time) }   // longer closures are not blinks
            }
        }
        blinks.removeAll { $0 < time - 60 }

        // 3. Landmark jitter: frame-to-frame acceleration of face-normalised points.
        let norm = all.map { CGPoint(x: ($0.x - eyeMid.x) / iod, y: ($0.y - eyeMid.y) / iod) }
        if time - prevT > 0.25 || prev.first?.count != norm.count { prev = [] }
        prev.append(norm); prevT = time
        if prev.count > 3 { prev.removeFirst() }
        if prev.count == 3 {
            // Per-point acceleration minus the face's shared motion (head turns move every point together),
            // then the median, so a few lost points do not count as shaking.
            let acc = (0..<norm.count).map { i in
                CGPoint(x: prev[2][i].x - 2 * prev[1][i].x + prev[0][i].x, y: prev[2][i].y - 2 * prev[1][i].y + prev[0][i].y) }
            let mean = centre(acc)
            let mags = acc.map { Double(hypot($0.x - mean.x, $0.y - mean.y)) }.sorted()
            jitter.add(time, mags[mags.count / 2] * 100, keep: 8)   // % of eye distance
        }

        // 4. Blend seams: radial luma profile from the face centre out through the jaw line.
        let fc = CGPoint(x: eyeMid.x, y: (eyeMid.y + mouthY) / 2)
        let steps = stride(from: 0.55, through: 1.0, by: 0.05).map { $0 }
        var inner = 0.0, band = 0.0
        for p in contour {
            let prof = steps.map { s in Double(px.luma(Int(fc.x + (p.x - fc.x) * s), Int(fc.y + (p.y - fc.y) * s))) }
            for k in 1..<(prof.count - 1) {
                let d2 = abs(prof[k + 1] - 2 * prof[k] + prof[k - 1])
                if steps[k] < 0.76 { inner += d2 } else if steps[k] < 0.96 { band += d2 }
            }
        }
        let nIn = Double(contour.count * 4), nBand = Double(contour.count * 4)
        seam.add(time, (band / nBand + 1) / (inner / nIn + 1), keep: 8)

        // 5. Noise and DCT residual: face vs background beside the head.
        let faceRect = CGRect(x: eyeMid.x - 0.22 * w, y: eyeLow + 0.02 * h, width: 0.44 * w, height: max(8, mouthY - eyeLow - 0.06 * h))
        let side = CGRect(x: 0, y: faceRect.minY, width: 0.5 * w, height: faceRect.height)
        let bgs = [side.offsetBy(dx: fb.minX - 1.0 * w, dy: 0), side.offsetBy(dx: fb.maxX + 0.5 * w, dy: 0),
                   CGRect(x: fb.midX - 0.3 * w, y: fb.minY - 0.9 * h, width: 0.6 * w, height: 0.4 * h)]
            .filter(px.inside)
        if let fp = px.patch(faceRect) {
            let bp = bgs.compactMap { px.patch($0) }.filter { p in let m = vDSP.mean(p.d); return m > 12 && m < 243 }
            if !bp.isEmpty {
                let fn = Texture.noise(fp) + 0.5, fd = Texture.highDCT(fp) + 0.002
                let bn = bp.map { Texture.noise($0) }.sorted()[bp.count / 2] + 0.5
                let bd = bp.map { Texture.highDCT($0) }.sorted()[bp.count / 2] + 0.002
                noise.add(time, log(fn / bn), keep: 8); dctS.add(time, log(fd / bd), keep: 8)
            }
        }

        // 6. Lighting: left/right shading of the face vs the shoulders below it.
        let chin = contour.map(\.y).max() ?? fb.maxY
        let sl = CGRect(x: fb.midX - 1.2 * w, y: chin + 0.35 * h, width: 0.8 * w, height: 0.5 * h)
        let sr = CGRect(x: fb.midX + 0.4 * w, y: chin + 0.35 * h, width: 0.8 * w, height: 0.5 * h)
        let fl = lcr.offsetBy(dx: -0.04 * w, dy: 0), frr = rcr.offsetBy(dx: 0.04 * w, dy: 0)
        if px.inside(sl), px.inside(sr), let a = px.meanRGB(fl), let b = px.meanRGB(frr),
           let c = px.meanRGB(sl), let d = px.meanRGB(sr) {
            func lum(_ v: SIMD3<Double>) -> Double { 0.299 * v.x + 0.587 * v.y + 0.114 * v.z }
            let hf = (lum(b) - lum(a)) / max(1, lum(b) + lum(a)), hs = (lum(d) - lum(c)) / max(1, lum(d) + lum(c))
            light.add(time, (hf * hs < 0 && abs(hf) > 0.05 && abs(hs) > 0.05) ? min(1, (abs(hf) + abs(hs)) * 3) : 0, keep: 8)
        }

        result.signals = signals(now: time)
        // A small face (under ~15% of the frame width) has too few skin pixels for pulse and noise to mean much:
        // they count less, and say so.
        if result.faceWidth < 0.15 {
            for i in result.signals.indices where ["pulse", "noise"].contains(result.signals[i].id) && result.signals[i].ready {
                result.signals[i].weight *= 0.3
                result.signals[i].detail += String(format: " (face is only %.0f%% of the frame wide: less reliable)", result.faceWidth * 100)
            }
        }
        let ready = result.signals.filter(\.ready)
        let wsum = ready.map(\.weight).reduce(0, +)
        result.score = ready.count >= 3 && wsum > 0 ? 100 * ready.map { $0.weight * $0.suspicion }.reduce(0, +) / wsum : nil
        return result
    }

    private func signals(now: Double) -> [CheckSignal] {
        var out: [CheckSignal] = []
        // Pulse
        var s = CheckSignal(id: "pulse", name: "Pulse in the skin", suspicion: 0, ready: false, detail: "Collecting 6 s of skin colour…", weight: 0.25)
        if let all = Pulse.estimate(pulseT, zip(forehead, cheeks).map { ($0 + $1) / 2 }),
           let f = Pulse.estimate(pulseT, forehead), let c = Pulse.estimate(pulseT, cheeks) {
            let agree = abs(f.bpm - c.bpm) <= 9
            s.ready = true
            // A clear pulse is good evidence of real skin. No readable pulse is weak evidence either way: webcams,
            // smiles, movement and call compression often hide it. So it sits at neutral (0.5), never at "fake".
            s.suspicion = clamp((1.5 - all.snr) / 5.5) * 0.5 + (agree || all.snr <= -4 ? 0 : 0.05)
            s.detail = all.snr >= 1.5 ? String(format: "Steady pulse ~%.0f bpm (SNR %.1f dB)%@", all.bpm, all.snr, agree ? ", forehead and cheeks agree" : "")
                : all.snr > -4 ? String(format: "Faint pulse ~%.0f bpm (SNR %.1f dB)", all.bpm, all.snr)
                : String(format: "No readable pulse (SNR %.1f dB): common on webcams, counts as neutral", all.snr)
        }
        out.append(s)
        // Blinks
        s = CheckSignal(id: "blink", name: "Blinking", suspicion: 0, ready: false, detail: "Watching the eyes…", weight: 0.15)
        let watched = min(60, now - firstFace)
        if watched >= 15 {
            let rate = Double(blinks.count) * 60 / watched
            s.ready = true
            // A blink lasts ~0.15 s: below ~12 analysed frames a second many are missed, so few blinks mean little.
            let fps = Double(faceFrames) / max(1, now - firstFace), slow = fps < 12
            s.suspicion = (rate < 2 ? 0.9 : rate < 5 ? 0.5 : rate > 50 ? 0.4 : 0) * (slow ? 0.3 : 1)
            s.detail = String(format: "%.0f blinks a minute (%d in %.0f s)%@%@", rate, blinks.count, watched,
                              rate < 5 ? ": unusually few" : rate > 50 ? ": unusually many" : ": normal",
                              slow ? String(format: " (only %.0f fps, blinks get missed)", fps) : "")
        }
        out.append(s)
        // Jitter
        s = CheckSignal(id: "jitter", name: "Landmark jitter", suspicion: 0, ready: false, detail: "Tracking face points…", weight: 0.15)
        if jitter.span >= 3, let j = jitter.median(last: 5) {
            s.ready = true; s.suspicion = clamp((j - 3) / 4)
            s.detail = String(format: "Points shake %.1f%% of eye distance per frame%@", j, j > 3 ? ": jumpy" : ": smooth")
        }
        out.append(s)
        // Seams
        s = CheckSignal(id: "seam", name: "Face-edge blend", suspicion: 0, ready: false, detail: "Reading the jaw line…", weight: 0.15)
        if seam.span >= 3, let r = seam.median(last: 5) {
            s.ready = true; s.suspicion = clamp((r - 1.6) / 1.5)
            s.detail = String(format: "Edge band vs inner face %.2f×%@", r, r > 1.6 ? ": a ring along the jaw" : ": no seam")
        }
        out.append(s)
        // Noise / DCT
        s = CheckSignal(id: "noise", name: "Noise and detail", suspicion: 0, ready: false, detail: "Needs background beside the head…", weight: 0.2)
        if noise.span >= 3, let n = noise.median(last: 5), let d = dctS.median(last: 5) {
            s.ready = true
            let m = max(abs(n), abs(d) * 0.8)
            s.suspicion = clamp((m - 0.6) / 1.0)
            s.detail = String(format: "Face vs background: noise %.1f×, fine detail %.1f×%@", exp(n), exp(d),
                              m > 0.6 ? (n < 0 ? ": face is too clean" : ": face is noisier") : ": they match")
        }
        out.append(s)
        // Lighting
        s = CheckSignal(id: "light", name: "Lighting direction", suspicion: 0, ready: false, detail: "Needs shoulders in view…", weight: 0.05)
        if light.span >= 3, let l = light.median(last: 5) {
            s.ready = true; s.suspicion = l * 0.6   // a window or desk lamp often lights a real face this way too
            s.detail = l > 0 ? "Face and shoulders lit from opposite sides" : "Face and shoulders lit from the same side"
        }
        out.append(s)
        return out
    }

    private func centre(_ p: [CGPoint]) -> CGPoint {
        CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
    }
    private func aspect(_ p: [CGPoint]) -> Double {
        let xs = p.map(\.x), ys = p.map(\.y)
        return Double((ys.max()! - ys.min()!) / max(1, xs.max()! - xs.min()!))
    }
}

func clamp(_ x: Double, _ lo: Double = 0, _ hi: Double = 1) -> Double { min(hi, max(lo, x)) }

/// This process's CPU use (all cores, 100 = one core) between two calls.
struct ProcessCPU {
    private var lastWall = Date(), lastCPU = ProcessCPU.cpuSeconds()
    static func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
    mutating func percent() -> Double {
        let now = Date(), c = ProcessCPU.cpuSeconds()
        defer { lastWall = now; lastCPU = c }
        let dt = now.timeIntervalSince(lastWall)
        return dt > 0 ? 100 * (c - lastCPU) / dt : 0
    }
}
