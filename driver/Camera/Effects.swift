// Kiyo Pro effects: background blur and replacement, subject tracking, eye contact (beta), lighting,
// face skins, gesture reactions and tears. All on this Mac with Apple's Vision and Core Image.
// Frames never leave the camera process and nothing is saved.
import Foundation
import CoreImage
import CoreText
import Vision

private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
private func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
private func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
private func centroid(_ p: [CGPoint]) -> CGPoint {
    guard !p.isEmpty else { return .zero }
    return CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
}

/// One face, in picture pixels (origin bottom left, like Core Image).
struct FaceInfo {
    var box: CGRect
    var leftEye: [CGPoint], rightEye: [CGPoint]
    var leftPupil: CGPoint?, rightPupil: CGPoint?
    var nose: [CGPoint], innerLips: [CGPoint], outerLips: [CGPoint]
    var yaw: CGFloat = 0
    var leftBrow: [CGPoint] = [], rightBrow: [CGPoint] = [], contour: [CGPoint] = []
    var eyeA: CGPoint { centroid(leftEye.isEmpty ? [box.origin] : leftEye) }
    var eyeB: CGPoint { centroid(rightEye.isEmpty ? [CGPoint(x: box.maxX, y: box.minY)] : rightEye) }
    /// Eye on the picture's left, eye on the picture's right.
    var eyes: (CGPoint, CGPoint) { eyeA.x < eyeB.x ? (eyeA, eyeB) : (eyeB, eyeA) }
    var angle: CGFloat { let (a, b) = eyes; return atan2(b.y - a.y, b.x - a.x) }
    var eyeMid: CGPoint { let (a, b) = eyes; return mid(a, b) }
    var unit: CGFloat { let (a, b) = eyes; return max(dist(a, b), box.width * 0.35) }
    /// A point in the face's own frame (x along the eyes, y up the face), in units of eye distance.
    func at(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        let c = cos(angle), s = sin(angle), d = unit, m = eyeMid
        return CGPoint(x: m.x + (u * c - v * s) * d, y: m.y + (u * s + v * c) * d)
    }
    /// Converts a picture point into the face frame (units of eye distance).
    func local(_ p: CGPoint) -> CGPoint {
        let c = cos(-angle), s = sin(-angle), d = unit, x = p.x - eyeMid.x, y = p.y - eyeMid.y
        return CGPoint(x: (x * c - y * s) / d, y: (x * s + y * c) / d)
    }
}

struct Particle {
    var sprite: String
    var p: CGPoint, v: CGPoint
    var size: CGFloat, rot: CGFloat, spin: CGFloat
    var life: CGFloat, maxLife: CGFloat
    var gravity: CGFloat
}

final class FXEngine {
    private let lock = NSLock()
    private var settings = FXSettings()
    // Results from the Vision queue
    private var mask: CIImage?
    private var faces: [FaceInfo] = []
    private var events: [(String, CGPoint)] = []
    private var crying: [Int] = []          // face indexes that are crying right now
    private var lastGesture = "none"
    // Vision
    private let visionQueue = DispatchQueue(label: "kiyo.vision", qos: .userInitiated)
    private var busy = false
    private let segReq: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()
    private let faceReq = VNDetectFaceLandmarksRequest()
    private let handReq: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest(); r.maximumHandCount = 2; return r
    }()
    private var visionFrames = 0
    // Hand pose is the costliest request. Full rate (every 2nd frame) only while a hand was seen
    // in the last 1.5 s; otherwise a quick scan 4 times a second to notice a hand coming in.
    private var lastHandSeen = Date.distantPast
    private var lastHandScan = Date.distantPast
    private var imageHeight: CGFloat = 1080
    private var streak: [String: Int] = [:]
    private var cooldown: [String: Date] = [:]
    private var droopBase: CGFloat?
    private var widthBase: CGFloat?
    private var restSamples = 0
    private var cryUntil = Date.distantPast
    private var cryCount = 0
    // Render state
    private var crop: CGRect?
    private var lastFaceSeen = Date.distantPast
    private var particles: [Particle] = []
    private var sprites: [String: CIImage] = [:]
    private var scenes: [String: CIImage] = [:]
    private let media = MediaBackground()
    private let lut = LUTBank()
    private let looks = Looks()
    private let t0 = Date()
    private var lastRender = Date()
    private var fps: Double = 0
    private var frameNo = 0
    // Style extras
    private var shakeUntil = Date.distantPast
    private var lastNudge = 0.0
    private var waveTrail: [(x: CGFloat, t: Date)] = []
    private var handsApart = false
    private var skinScores: [String: Double] = [:]
    private let measure = CIContext(options: [.cacheIntermediates: false])

    init() {
        if let saved = UserDefaults.standard.string(forKey: "fx") { settings = FXSettings.decode(saved) }
        lastNudge = settings.nudgeAt
    }

    // MARK: settings and status (called from the camera property queue)

    func update(json: String) {
        let s = FXSettings.decode(json)
        lock.lock(); let old = (settings.source, settings.quality); settings = s
        // A nudge sent in the last 2 s shakes the picture (an old one from a saved profile never does).
        if s.nudgeAt != lastNudge {
            lastNudge = s.nudgeAt
            if abs(Date().timeIntervalSince1970 - s.nudgeAt) < 2 { shakeUntil = Date().addingTimeInterval(0.8) }
        }
        lock.unlock()
        UserDefaults.standard.set(s.json, forKey: "fx")
        if s.source != old.0 || s.quality != old.1 { onSource?(s.source, s.quality) }
    }

    /// Called when Kiyo Studio picks another camera or quality to film with.
    var onSource: ((String, String) -> Void)?
    var source: String { lock.lock(); defer { lock.unlock() }; return settings.source }
    var quality: String { lock.lock(); defer { lock.unlock() }; return settings.quality }

    var settingsJSON: String { lock.lock(); defer { lock.unlock() }; return settings.json }

    var statusJSON: String {
        lock.lock(); defer { lock.unlock() }
        let d: [String: Any] = ["fps": (fps * 10).rounded() / 10, "faces": faces.count,
                                "gesture": lastGesture, "crying": !crying.isEmpty,
                                "segmentation": mask != nil, "framing": crop != nil, "version": 1,
                                "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?",
                                "skin": skinScores, "shaking": Date() < shakeUntil]
        return (try? JSONSerialization.data(withJSONObject: d)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    // MARK: per frame

    /// `pb` is the camera buffer, `img` the same frame already fitted to the output size.
    func process(_ pb: CVPixelBuffer, _ img: CIImage) -> CIImage {
        lock.lock(); let s = settings; lock.unlock()
        let now = Date()
        let dt = CGFloat(min(0.1, now.timeIntervalSince(lastRender)))
        fps = fps == 0 ? 30 : fps * 0.95 + (1 / max(0.001, Double(dt))) * 0.05
        lastRender = now
        frameNo += 1
        let ext = img.extent

        let needMask = s.bg != "none" || s.light == "neon" || s.outfit != "none"
        let needFace = s.frame || s.eyes || s.skin != "none" || s.tears || s.light == "studio" || s.debug || s.wantsLooks
            || s.skinMetrics
        let needHands = s.hearts || s.thumbs || s.peace || s.rock || s.wave || s.clap || s.confetti
        if !needMask { lock.lock(); mask = nil; lock.unlock() }
        if !needFace { lock.lock(); faces = []; lock.unlock() }
        if needMask || needFace || needHands { analyse(pb, ext: ext, mask: needMask, face: needFace, hands: needHands, s: s) }

        lock.lock()
        let m = mask, fs = faces, ev = events, cry = crying, gesture = lastGesture
        events.removeAll()
        lock.unlock()

        if s.skinMetrics, let f = fs.first, frameNo % 15 == 0 { measureSkin(img, f) }
        else if !s.skinMetrics, !skinScores.isEmpty { lock.lock(); skinScores = [:]; lock.unlock() }
        var out = img
        if s.eyes, !fs.isEmpty { out = eyeContact(out, fs, strength: CGFloat(s.eyeStrength)) }
        if s.bg != "none", let m = m { out = background(out, mask: m, s: s, ext: ext) }
        out = picture(out, s)
        out = lighting(out, s, faces: fs, mask: m, ext: ext)
        if s.wantsLooks { out = looks.render(out, faces: fs, mask: m, s: s, dt: dt) }
        if s.skin != "none" { for (i, f) in fs.enumerated() { out = skin(out, f, s.skin, dt: dt, first: i == 0) } }
        for (name, at) in ev { spawn(name, at: at, ext: ext) }
        if s.tears { for i in cry where i < fs.count { tears(fs[i]) } }
        out = drawParticles(out, dt: dt, ext: ext)
        if s.debug { out = debugOverlay(out, fs, gesture) }
        out = framing(out, s, faces: fs, ext: ext)
        if s.mirror {
            out = out.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -ext.width, y: 0))
        }
        if s.sharpen > 0.01 {
            out = out.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: s.sharpen])
        }
        if s.overlay != "none" { out = overlay(s.overlay, ext: ext).composited(over: out) }
        out = shake(out, ext: ext, now: now)
        return out.cropped(to: ext)
    }

    // MARK: Vision (runs beside the render so the picture never waits)

    private func analyse(_ pb: CVPixelBuffer, ext: CGRect, mask wantMask: Bool, face wantFace: Bool,
                         hands wantHands: Bool, s: FXSettings) {
        lock.lock()
        if busy { lock.unlock(); return }
        busy = true
        lock.unlock()
        visionQueue.async { [self] in
            defer { lock.lock(); busy = false; lock.unlock() }
            visionFrames += 1
            var reqs: [VNRequest] = []
            if wantMask { reqs.append(segReq) }
            if wantFace { reqs.append(faceReq) }
            let now = Date()
            let handsRecent = now.timeIntervalSince(lastHandSeen) < 1.5
            let doHands = wantHands && (handsRecent ? visionFrames % 2 == 0 : now.timeIntervalSince(lastHandScan) >= 0.25)
            if doHands { lastHandScan = now }
            if doHands { reqs.append(handReq) }
            guard !reqs.isEmpty else { return }
            let h = VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up, options: [:])
            do { try h.perform(reqs) } catch { klog.error("vision: \(error.localizedDescription, privacy: .public)"); return }
            let size = ext.size

            var newMask: CIImage?
            if wantMask, let r = segReq.results?.first {
                let mi = CIImage(cvPixelBuffer: r.pixelBuffer)
                newMask = mi.transformed(by: CGAffineTransform(scaleX: size.width / mi.extent.width,
                                                               y: size.height / mi.extent.height))
            }
            var newFaces: [FaceInfo] = []
            if wantFace {
                for o in (faceReq.results ?? []).prefix(4) {
                    let b = VNImageRectForNormalizedRect(o.boundingBox, Int(size.width), Int(size.height))
                    let lm = o.landmarks
                    func pts(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] { r?.pointsInImage(imageSize: size) ?? [] }
                    newFaces.append(FaceInfo(box: b, leftEye: pts(lm?.leftEye), rightEye: pts(lm?.rightEye),
                                             leftPupil: pts(lm?.leftPupil).first, rightPupil: pts(lm?.rightPupil).first,
                                             nose: pts(lm?.nose), innerLips: pts(lm?.innerLips),
                                             outerLips: pts(lm?.outerLips), yaw: CGFloat(o.yaw?.doubleValue ?? 0),
                                             leftBrow: pts(lm?.leftEyebrow), rightBrow: pts(lm?.rightEyebrow),
                                             contour: pts(lm?.faceContour)))
                }
                newFaces.sort { $0.box.width > $1.box.width }
            }
            var newEvents: [(String, CGPoint)] = []
            var gestureName: String?
            if doHands {
                let hands = (handReq.results ?? []).compactMap { Hand($0, size: size) }
                if !hands.isEmpty { lastHandSeen = now }
                imageHeight = size.height
                for (g, at) in gestures(hands, s, faceTop: newFaces.first?.box.maxY) {
                    gestureName = g
                    let n = (streak[g] ?? 0) + 1
                    streak[g] = n
                    if n >= 2 { newEvents.append((g, at)) }
                }
                for k in streak.keys where !(gestureName.map { $0 == k } ?? false) { streak[k] = 0 }
                for (g, at) in motions(hands, s) { gestureName = g; newEvents.append((g, at)) }
            }
            var newCry: [Int] = []
            if s.tears, let f = newFaces.first, isPouting(f) { newCry = [0] }

            lock.lock()
            if wantMask { mask = newMask }
            if wantFace { faces = newFaces.enumerated().map { i, n in i < faces.count ? steady(n, faces[i]) : n } }
            events.append(contentsOf: newEvents)
            crying = newCry
            if let g = gestureName { lastGesture = g } else if doHands { lastGesture = "none" }
            lock.unlock()
        }
    }

    /// Crying pout: mouth corners pulled down further than this person's usual face, held for a moment.
    private func isPouting(_ f: FaceInfo) -> Bool {
        guard f.outerLips.count >= 6 else { return Date() < cryUntil }
        let l = f.outerLips.map { f.local($0) }
        guard let left = l.min(by: { $0.x < $1.x }), let right = l.max(by: { $0.x < $1.x }) else { return false }
        let centerY = l.map(\.y).reduce(0, +) / CGFloat(l.count)
        let droop = centerY - (left.y + right.y) / 2          // > 0 when the corners sit low
        let width = right.x - left.x
        // The first ~1 s learns this person's resting mouth; after that the baseline follows slowly.
        restSamples += 1
        if restSamples <= 30 {
            droopBase = droopBase.map { $0 * 0.8 + droop * 0.2 } ?? droop
            widthBase = widthBase.map { $0 * 0.8 + width * 0.2 } ?? width
            return false
        }
        let db = droopBase ?? droop, wb = widthBase ?? width
        // Talking or smiling opens the mouth: never a pout.
        let height = (l.map(\.y).max() ?? 0) - (l.map(\.y).min() ?? 0)
        let open = width > 0 && height / width > 0.42
        // Pout needs BOTH: corners clearly lower than usual AND the mouth clearly narrower than usual.
        let pout = !open && (droop - db) > 0.05 && width < wb * 0.93
        if pout { cryCount += 1 } else { cryCount = max(0, cryCount - 2) }
        // The baseline always follows slowly (~7 s), so a resting face that reads "sad" stops counting as crying.
        droopBase = db * 0.995 + droop * 0.005
        widthBase = wb * 0.995 + width * 0.005
        if cryCount >= 18 { cryUntil = Date().addingTimeInterval(1.5); cryCount = 18 }
        return Date() < cryUntil
    }

    // MARK: hands

    struct Hand {
        var j: [VNHumanHandPoseObservation.JointName: CGPoint] = [:]
        var size: CGFloat = 1
        init?(_ o: VNHumanHandPoseObservation, size img: CGSize) {
            guard let all = try? o.recognizedPoints(.all) else { return nil }
            for (k, p) in all where p.confidence > 0.3 {
                j[k] = CGPoint(x: p.location.x * img.width, y: p.location.y * img.height)
            }
            guard let w = j[.wrist], let m = j[.middleMCP] else { return nil }
            size = max(10, dist(w, m))
        }
        func extended(_ tip: VNHumanHandPoseObservation.JointName, _ pip: VNHumanHandPoseObservation.JointName) -> Bool {
            guard let t = j[tip], let p = j[pip], let w = j[.wrist] else { return false }
            return dist(t, w) > dist(p, w) * 1.15
        }
        /// All four fingers straight: an open palm.
        var open: Bool {
            extended(.indexTip, .indexPIP) && extended(.middleTip, .middlePIP)
                && extended(.ringTip, .ringPIP) && extended(.littleTip, .littlePIP)
        }
        func curled(_ tip: VNHumanHandPoseObservation.JointName, _ pip: VNHumanHandPoseObservation.JointName) -> Bool {
            guard let t = j[tip], let p = j[pip], let w = j[.wrist] else { return false }
            return dist(t, w) < dist(p, w) * 1.05
        }
    }

    private func gestures(_ hands: [Hand], _ s: FXSettings, faceTop: CGFloat?) -> [(String, CGPoint)] {
        var out: [(String, CGPoint)] = []
        if s.hearts, hands.count == 2 {
            let a = hands[0], b = hands[1]
            if let ai = a.j[.indexTip], let bi = b.j[.indexTip], let at = a.j[.thumbTip], let bt = b.j[.thumbTip] {
                let k = (a.size + b.size) / 2
                if dist(ai, bi) < k * 0.7, dist(at, bt) < k * 0.7, (ai.y + bi.y) / 2 > (at.y + bt.y) / 2 {
                    out.append(("heart", centroid([ai, bi, at, bt])))
                }
            }
        }
        // Confetti: both hands open and raised high.
        if s.confetti, hands.count == 2, hands.allSatisfy({ $0.open }),
           let a = hands[0].j[.wrist], let b = hands[1].j[.wrist],
           min(a.y, b.y) > (faceTop ?? imageHeight * 0.6) {
            out.append(("confetti", mid(a, b)))
        }
        for h in hands {
            guard let w = h.j[.wrist] else { continue }
            let at = h.j[.middleTip] ?? w
            let iE = h.extended(.indexTip, .indexPIP), mE = h.extended(.middleTip, .middlePIP)
            let rC = h.curled(.ringTip, .ringPIP), lC = h.curled(.littleTip, .littlePIP)
            let lE = h.extended(.littleTip, .littlePIP)
            let iC = h.curled(.indexTip, .indexPIP), mC = h.curled(.middleTip, .middlePIP)
            if s.peace, iE, mE, rC, lC, let a = h.j[.indexTip], let b = h.j[.middleTip], dist(a, b) > h.size * 0.25 {
                out.append(("peace", at)); continue
            }
            if s.rock, iE, lE, mC, rC { out.append(("rock", h.j[.indexTip] ?? at)); continue }
            if s.thumbs, iC, mC, rC, lC, let t = h.j[.thumbTip], let ip = h.j[.thumbIP],
               t.y > ip.y + h.size * 0.15,
               [h.j[.indexTip], h.j[.middleTip], h.j[.ringTip], h.j[.littleTip]].compactMap({ $0 }).allSatisfy({ t.y > $0.y + h.size * 0.3 }) {
                out.append(("thumbs", t))
            }
        }
        return out
    }

    // MARK: background

    private func background(_ img: CIImage, mask m: CIImage, s: FXSettings, ext: CGRect) -> CIImage {
        let soft = m.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 2.5]).cropped(to: ext)
        let back: CIImage
        switch s.bg {
        case "blur":
            let half = CGAffineTransform(scaleX: 0.5, y: 0.5)
            back = img.transformed(by: half).clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: s.blur / 2])
                .transformed(by: half.inverted()).cropped(to: ext)
        case "custom": back = media.image(s.media, ext: ext) ?? scene("studio", ext: ext)
        case "fixed": back = scene(FXSettings.fixedScenes.contains(s.scene) ? s.scene : "studio", ext: ext)
        default: back = dynamicScene(FXSettings.dynamicScenes.contains(s.scene) ? s.scene : "aurora", ext: ext)
        }
        return img.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: back,
                                                                   kCIInputMaskImageKey: soft])
    }

    private func draw(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> CIImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CIImage.empty() }
        body(c)
        guard let cg = c.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: cg)
    }

    private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// Small repeatable random numbers, so fur looks the same every frame.
    private struct Seeded {
        var x: UInt64
        init(_ s: UInt64) { x = s &* 0x9E3779B97F4A7C15 | 1 }
        mutating func next() -> CGFloat {
            x ^= x << 13; x ^= x >> 7; x ^= x << 17
            return CGFloat(x % 10_000) / 10_000
        }
    }

    private func radial(_ c: CGContext, _ colors: [CGColor], at p: CGPoint, r: CGFloat, sy: CGFloat = 1) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
        c.saveGState()
        c.translateBy(x: p.x, y: p.y); c.scaleBy(x: 1, y: sy)
        c.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: r, options: [])
        c.restoreGState()
    }

    /// Shades a shape like fur: a light-to-dark fill, hundreds of short strands, and a fuzzy edge.
    private func fur(_ c: CGContext, _ p: CGPath, light: CGColor, dark: CGColor, top: CGColor, bottom: CGColor,
                     seed: UInt64, down: Bool) {
        let b = p.boundingBox
        c.saveGState(); c.addPath(p); c.clip()
        gradient(c, [top, bottom], from: CGPoint(x: 0, y: b.maxY), to: CGPoint(x: 0, y: b.minY))
        var r = Seeded(seed)
        c.setLineCap(.round)
        for i in 0..<900 {
            let x = b.minX + r.next() * b.width, y = b.minY + r.next() * b.height
            let len = 10 + r.next() * 18
            let ang = (down ? -CGFloat.pi / 2 : CGFloat.pi / 2) + (r.next() - 0.5) * 0.7 + (x - b.midX) / b.width * 0.6
            c.setStrokeColor((i % 2 == 0 ? light : dark).copy(alpha: 0.18 + r.next() * 0.22)!)
            c.setLineWidth(1.2 + r.next() * 1.6)
            c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x + cos(ang) * len, y: y + sin(ang) * len)); c.strokePath()
        }
        c.restoreGState()
        // Fuzzy rim: short hairs poking out of the outline.
        c.saveGState()
        c.addPath(p); c.setLineWidth(10); c.setLineDash(phase: 0, lengths: [2, 3])
        c.setStrokeColor(top.copy(alpha: 0.55)!); c.strokePath()
        c.restoreGState()
    }

    private func gradient(_ c: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
        c.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private func gridLines(_ c: CGContext, w: CGFloat, h: CGFloat, step: CGFloat, offset: CGFloat) {
        // A floor grid that runs to a horizon, in neon green.
        let horizon = h * 0.42
        c.setLineWidth(2)
        c.setStrokeColor(rgb(0.27, 0.84, 0.17, 0.55))
        for i in -14...14 {
            c.move(to: CGPoint(x: w / 2 + CGFloat(i) * step * 0.35, y: horizon))
            c.addLine(to: CGPoint(x: w / 2 + CGFloat(i) * step * 3, y: 0))
        }
        c.strokePath()
        var y = horizon
        var gap = step * 0.15 + offset * 0.15
        while y > 0 {
            c.setStrokeColor(rgb(0.27, 0.84, 0.17, 0.25 + 0.4 * (1 - y / horizon)))
            c.move(to: CGPoint(x: 0, y: y)); c.addLine(to: CGPoint(x: w, y: y)); c.strokePath()
            y -= gap; gap *= 1.28
        }
    }

    private func bokeh(_ c: CGContext, w: CGFloat, h: CGFloat, seed: UInt64, colors: [CGColor]) {
        var r = seed
        func rnd() -> CGFloat { r = r &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(r >> 33) / CGFloat(UInt32.max >> 1) }
        for _ in 0..<26 {
            let rad = 30 + rnd() * 120
            c.setFillColor(colors[Int(rnd() * CGFloat(colors.count)) % colors.count])
            c.fillEllipse(in: CGRect(x: rnd() * w - rad, y: rnd() * h - rad, width: rad * 2, height: rad * 2))
        }
    }

    private func scene(_ name: String, ext: CGRect) -> CIImage {
        if let s = scenes[name] { return s }
        let w = Int(ext.width), h = Int(ext.height), W = CGFloat(w), H = CGFloat(h)
        var img: CIImage
        switch name {
        case "grid":
            img = draw(w, h) { c in
                gradient(c, [rgb(0.02, 0.03, 0.02), rgb(0.03, 0.09, 0.04), rgb(0.01, 0.01, 0.01)],
                         from: CGPoint(x: 0, y: H), to: CGPoint(x: 0, y: 0))
                gridLines(c, w: W, h: H, step: 120, offset: 0)
            }
        case "sunset":
            img = draw(w, h) { c in
                gradient(c, [rgb(0.98, 0.55, 0.25), rgb(0.85, 0.3, 0.45), rgb(0.25, 0.12, 0.4)],
                         from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: H))
                c.setFillColor(rgb(1, 0.85, 0.5, 0.9))
                c.fillEllipse(in: CGRect(x: W * 0.62, y: H * 0.18, width: H * 0.32, height: H * 0.32))
            }
        case "office":
            img = draw(w, h) { c in
                gradient(c, [rgb(0.55, 0.5, 0.45), rgb(0.32, 0.3, 0.28)], from: CGPoint(x: 0, y: H), to: CGPoint(x: 0, y: 0))
                bokeh(c, w: W, h: H, seed: 7, colors: [rgb(1, 0.9, 0.7, 0.35), rgb(0.9, 0.95, 1, 0.3), rgb(1, 0.8, 0.5, 0.3)])
            }.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 18]).cropped(to: ext)
        default: // studio
            img = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: W * 0.5, y: H * 0.6), "inputRadius0": 80, "inputRadius1": W * 0.75,
                "inputColor0": CIColor(red: 0.36, green: 0.38, blue: 0.42), "inputColor1": CIColor(red: 0.05, green: 0.06, blue: 0.08)
            ])!.outputImage!.cropped(to: ext)
        }
        // Render once so later frames reuse plain pixels.
        if let cg = CIContext().createCGImage(img, from: ext) { img = CIImage(cgImage: cg) }
        scenes[name] = img
        return img
    }

    private func dynamicScene(_ name: String, ext: CGRect) -> CIImage {
        let t = CGFloat(Date().timeIntervalSince(t0)), W = ext.width, H = ext.height
        switch name {
        case "flow":
            let step: CGFloat = 120
            let off = (t * 60).truncatingRemainder(dividingBy: step)
            let key = "flow\(Int(off / 4))"
            if let c = scenes[key] { return c }
            let img = draw(Int(W), Int(H)) { c in
                gradient(c, [rgb(0.02, 0.03, 0.02), rgb(0.03, 0.1, 0.04), rgb(0.01, 0.01, 0.01)],
                         from: CGPoint(x: 0, y: H), to: CGPoint(x: 0, y: 0))
                gridLines(c, w: W, h: H, step: step, offset: CGFloat(Int(off / 4)) * 4)
            }
            if scenes.count > 60 { scenes = scenes.filter { !$0.key.hasPrefix("flow") } }
            scenes[key] = img
            return img
        case "bokeh":
            var base = scene("office", ext: ext)
            for i in 0..<3 {
                let key = "bokeh\(i)"
                let layer = scenes[key] ?? {
                    let l = draw(Int(W + 240), Int(H + 240)) { c in
                        bokeh(c, w: W + 240, h: H + 240, seed: UInt64(11 + i * 31),
                              colors: [rgb(0.27, 0.84, 0.17, 0.35), rgb(0.6, 0.3, 1, 0.3), rgb(0.2, 0.7, 1, 0.3)])
                    }.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 10 + i * 8])
                        .cropped(to: CGRect(x: 0, y: 0, width: W + 240, height: H + 240))
                    scenes[key] = l; return l
                }()
                let k = CGFloat(i + 1)
                let dx = -120 + sin(t * 0.3 * k) * 110, dy = -120 + cos(t * 0.23 * k) * 110
                base = layer.transformed(by: CGAffineTransform(translationX: dx, y: dy)).composited(over: base)
            }
            return base.cropped(to: ext)
        case "pulse":
            let hue = sin(t * 0.6) * 1.2
            return scene("grid", ext: ext).applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: hue])
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.4 * sin(t * 2.2)])
        default: // aurora
            var img = CIImage(color: CIColor(red: 0.02, green: 0.03, blue: 0.05)).cropped(to: ext)
            let blobs: [(CIColor, CGFloat, CGFloat)] = [(CIColor(red: 0.2, green: 0.9, blue: 0.4), 0.21, 0),
                                                        (CIColor(red: 0.1, green: 0.6, blue: 0.9), 0.17, 2),
                                                        (CIColor(red: 0.6, green: 0.2, blue: 0.9), 0.13, 4)]
            for (col, sp, ph) in blobs {
                let c = CIVector(x: W * (0.5 + 0.35 * sin(t * sp + ph)), y: H * (0.55 + 0.3 * cos(t * sp * 1.3 + ph)))
                let g = CIFilter(name: "CIRadialGradient", parameters: [
                    "inputCenter": c, "inputRadius0": 0, "inputRadius1": W * 0.45,
                    "inputColor0": CIColor(red: col.red * 0.8, green: col.green * 0.8, blue: col.blue * 0.8, alpha: 1),
                    "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0)])!.outputImage!.cropped(to: ext)
                img = g.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: img])
            }
            return img
        }
    }

    // MARK: picture and light

    private func gains(_ img: CIImage, r: CGFloat, g: CGFloat, b: CGFloat) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                                                         "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                                                         "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0)])
    }

    private func picture(_ img: CIImage, _ s: FXSettings) -> CIImage {
        var o = img
        if abs(s.exposure) > 0.01 { o = o.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: s.exposure]) }
        if abs(s.brightness) > 0.005 || abs(s.contrast - 1) > 0.01 || abs(s.saturation - 1) > 0.01 {
            o = o.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: s.brightness,
                                                                 kCIInputContrastKey: s.contrast,
                                                                 kCIInputSaturationKey: s.saturation])
        }
        if abs(s.vibrance) > 0.01 { o = o.applyingFilter("CIVibrance", parameters: ["inputAmount": s.vibrance]) }
        if abs(s.warmth) > 0.01 || abs(s.tint) > 0.01 {
            o = gains(o, r: 1 + 0.12 * s.warmth, g: 1 - 0.08 * s.tint, b: 1 - 0.12 * s.warmth)
        }
        if !s.lut.isEmpty, let graded = lut.apply(o, s.lut) { o = graded }
        return o
    }

    private func lighting(_ img: CIImage, _ s: FXSettings, faces: [FaceInfo], mask: CIImage?, ext: CGRect) -> CIImage {
        switch s.light {
        case "warm": return gains(img, r: 1.08, g: 1.0, b: 0.88)
        case "cool": return gains(img, r: 0.92, g: 1.0, b: 1.1)
        case "noir": return img.applyingFilter("CIPhotoEffectNoir")
        case "vivid":
            return img.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.6])
                .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.1])
        case "sunset":
            let g = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: ext.height), "inputPoint1": CIVector(x: ext.width, y: 0),
                "inputColor0": CIColor(red: 1, green: 0.6, blue: 0.3), "inputColor1": CIColor(red: 0.5, green: 0.3, blue: 0.8)
            ])!.outputImage!.cropped(to: ext)
            let tinted = g.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: img])
            return img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: tinted, kCIInputTimeKey: 0.55])
        case "studio":
            // A soft key light on the face: brighter and a little warmer where the face is.
            let f = faces.first
            let c = f.map { CGPoint(x: $0.box.midX, y: $0.box.midY) } ?? CGPoint(x: ext.midX, y: ext.midY)
            let r = f?.box.width ?? ext.width * 0.2
            let lit = gains(img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.55]), r: 1.04, g: 1.0, b: 0.97)
                .applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": 0.6])
            let m = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: c.x, y: c.y), "inputRadius0": r * 0.5, "inputRadius1": r * 1.9,
                "inputColor0": CIColor.white, "inputColor1": CIColor.black])!.outputImage!.cropped(to: ext)
            return lit.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: m])
        case "neon":
            // A green rim light around the person, plus a magenta fill from the other side.
            var o = img
            if let m = mask {
                let halo = m.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 9])
                    .applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: m])
                let glow = halo.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0.27, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0.84, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0.17, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 1, y: 0, z: 0, w: 0)])
                    .clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 7]).cropped(to: ext)
                o = glow.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: o])
            }
            let side = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: ext.width, y: 0),
                "inputColor0": CIColor(red: 0.27, green: 0.84, blue: 0.17, alpha: 0.35),
                "inputColor1": CIColor(red: 0.8, green: 0.2, blue: 0.9, alpha: 0.35)])!.outputImage!.cropped(to: ext)
            return side.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: o])
        default: return img
        }
    }

    // MARK: eye contact

    /// Gaze warp: pixels near the iris slide up toward the lens; the pull fades to zero at the eyelids,
    /// so lids, lashes and skin stay put and the white of the eye stretches to fill in below the iris.
    /// (The classic warp-field method behind gaze-correction tools, done on this Mac with no model.)
    private static let gazeKernel = CIWarpKernel(source: """
    kernel vec2 gaze(vec2 m, vec2 ax, vec2 ay, vec2 t, vec2 d, float r) {
        vec2 p = destCoord();
        vec2 q = p - m;
        float u = dot(q, ax), v = dot(q, ay);
        float e = clamp((1.0 - (u * u + v * v)) * 2.2, 0.0, 1.0);
        e = e * e * (3.0 - 2.0 * e);
        vec2 k = p - t;
        float g = exp(-dot(k, k) / (r * r));
        return p - d * e * g;
    }
    """)

    private func eyeContact(_ img: CIImage, _ fs: [FaceInfo], strength: CGFloat) -> CIImage {
        guard let kernel = Self.gazeKernel, strength > 0 else { return img }
        var o = img
        for f in fs.prefix(2) where abs(f.yaw) < 0.6 {
            for (eye, pupil) in [(f.leftEye, f.leftPupil), (f.rightEye, f.rightPupil)] {
                guard eye.count >= 6 else { continue }
                let local = eye.map { f.local($0) }
                let lx = local.map(\.x), ly = local.map(\.y)
                let a = (lx.max()! - lx.min()!) * f.unit / 2, b = (ly.max()! - ly.min()!) * f.unit / 2
                guard a > 5, b > a * 0.12 else { continue }                 // eye shut or too small: leave it
                let midL = CGPoint(x: (lx.max()! + lx.min()!) / 2, y: (ly.max()! + ly.min()!) / 2)
                let m = f.at(midL.x, midL.y)
                // Vision sometimes hands back a pupil at NaN or far off the eye: use the eye centre then.
                let iris = pupil.flatMap { $0.x.isFinite && $0.y.isFinite && hypot($0.x - m.x, $0.y - m.y) < a * 1.5 ? $0 : nil } ?? m
                let ip = f.local(iris)
                // Looking at the screen puts the iris low: lift it to just above the middle, never past the lid.
                let lift = min(b * 0.85, max(b * 0.45, (midL.y - ip.y) * f.unit + b * 0.5)) * strength
                let centre = (midL.x - ip.x) * f.unit * 0.4 * strength
                let c = cos(f.angle), sn = sin(f.angle)
                let d = CGPoint(x: centre * c - lift * sn, y: centre * sn + lift * c)
                let t = CGPoint(x: iris.x + d.x, y: iris.y + d.y)          // where the iris ends up
                let ex = CIVector(x: c / a, y: sn / a), ey = CIVector(x: -sn / (b * 1.3), y: c / (b * 1.3))
                let r = max(a * 0.75, 4)
                let pad = max(a, b) * 0.6
                let box = CGRect(x: m.x - a - pad, y: m.y - a - pad, width: (a + pad) * 2, height: (a + pad) * 2).integral
                // One NaN here breaks the warp's tiling and smears the whole frame, so check every number first.
                let nums = [m.x, m.y, a, b, d.x, d.y, t.x, t.y, c, sn, r]
                guard nums.allSatisfy({ $0.isFinite }), hypot(d.x, d.y) < b * 2 + 1,
                      img.extent.intersects(box), box.width < img.extent.width / 3 else { continue }
                guard let w = kernel.apply(extent: box, roiCallback: { _, rr in rr.insetBy(dx: -abs(d.x) - 4, dy: -abs(d.y) - 4) },
                                           image: img.clampedToExtent(),
                                           arguments: [CIVector(cgPoint: m), ex, ey, CIVector(cgPoint: t),
                                                       CIVector(x: d.x, y: d.y), r]) else { continue }
                o = w.cropped(to: box).composited(over: o).cropped(to: img.extent)
            }
        }
        return o
    }

    /// Eases landmarks between detections so stickers sit still instead of jittering.
    private func steady(_ n: FaceInfo, _ p: FaceInfo) -> FaceInfo {
        guard abs(n.box.midX - p.box.midX) < n.box.width * 0.35, abs(n.box.midY - p.box.midY) < n.box.height * 0.35 else { return n }
        let jump = dist(CGPoint(x: n.box.midX, y: n.box.midY), CGPoint(x: p.box.midX, y: p.box.midY)) / max(1, n.box.width)
        let k: CGFloat = jump > 0.08 ? 0.85 : 0.55   // follow fast moves, smooth small shakes
        func mix(_ a: [CGPoint], _ b: [CGPoint]) -> [CGPoint] {
            a.count == b.count ? zip(a, b).map { CGPoint(x: $1.x + ($0.x - $1.x) * k, y: $1.y + ($0.y - $1.y) * k) } : a
        }
        func mixP(_ a: CGPoint?, _ b: CGPoint?) -> CGPoint? { mix(a.map { [$0] } ?? [], b.map { [$0] } ?? []).first ?? a }
        var o = n
        o.box = CGRect(x: p.box.minX + (n.box.minX - p.box.minX) * k, y: p.box.minY + (n.box.minY - p.box.minY) * k,
                       width: p.box.width + (n.box.width - p.box.width) * k, height: p.box.height + (n.box.height - p.box.height) * k)
        o.leftEye = mix(n.leftEye, p.leftEye); o.rightEye = mix(n.rightEye, p.rightEye)
        o.leftPupil = mixP(n.leftPupil, p.leftPupil); o.rightPupil = mixP(n.rightPupil, p.rightPupil)
        o.nose = mix(n.nose, p.nose); o.innerLips = mix(n.innerLips, p.innerLips); o.outerLips = mix(n.outerLips, p.outerLips)
        o.yaw = p.yaw + (n.yaw - p.yaw) * k
        o.leftBrow = mix(n.leftBrow, p.leftBrow); o.rightBrow = mix(n.rightBrow, p.rightBrow); o.contour = mix(n.contour, p.contour)
        return o
    }

    // MARK: skins

    private func sprite(_ name: String) -> CIImage {
        if let s = sprites[name] { return s }
        let s: CIImage
        switch name {
        case "dogEar":
            s = draw(420, 360) { c in
                let p = CGMutablePath()
                p.move(to: CGPoint(x: 344, y: 74))
                p.addCurve(to: CGPoint(x: 292, y: 284), control1: CGPoint(x: 380, y: 126), control2: CGPoint(x: 360, y: 246))
                p.addCurve(to: CGPoint(x: 94, y: 318), control1: CGPoint(x: 242, y: 326), control2: CGPoint(x: 142, y: 346))
                p.addCurve(to: CGPoint(x: 32, y: 226), control1: CGPoint(x: 46, y: 306), control2: CGPoint(x: 20, y: 268))
                p.addCurve(to: CGPoint(x: 184, y: 72), control1: CGPoint(x: 50, y: 150), control2: CGPoint(x: 116, y: 82))
                p.addCurve(to: CGPoint(x: 344, y: 74), control1: CGPoint(x: 246, y: 54), control2: CGPoint(x: 314, y: 44))
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: rgb(0.06, 0.025, 0.01, 0.48))
                c.addPath(p); c.setFillColor(rgb(0.42, 0.26, 0.13)); c.fillPath()
                c.restoreGState()
                fur(c, p, light: rgb(0.72, 0.51, 0.31), dark: rgb(0.23, 0.12, 0.045),
                    top: rgb(0.67, 0.45, 0.25), bottom: rgb(0.28, 0.145, 0.055), seed: 11, down: false)
                c.saveGState(); c.addPath(p); c.clip()
                radial(c, [rgb(0.92, 0.63, 0.42, 0.48), rgb(0.47, 0.23, 0.13, 0.28), rgb(0.24, 0.1, 0.04, 0)],
                       at: CGPoint(x: 170, y: 228), r: 154, sy: 0.72)
                radial(c, [rgb(0.12, 0.045, 0.015, 0.56), rgb(0.12, 0.045, 0.015, 0)],
                       at: CGPoint(x: 306, y: 116), r: 105, sy: 0.75)
                c.restoreGState()
                c.setStrokeColor(rgb(1, 0.86, 0.68, 0.42)); c.setLineWidth(3); c.setLineCap(.round)
                c.move(to: CGPoint(x: 58, y: 255)); c.addCurve(to: CGPoint(x: 270, y: 311),
                                                               control1: CGPoint(x: 105, y: 330), control2: CGPoint(x: 218, y: 329)); c.strokePath()
                var r = Seeded(111)
                for _ in 0..<260 {
                    let u = r.next(), x = 34 + u * 330, crown = 218 + sin(u * .pi) * 108
                    let y = crown + (r.next() - 0.55) * 18, len = 8 + r.next() * 18
                    c.setStrokeColor(rgb(0.88, 0.67, 0.43, 0.28 + r.next() * 0.34)); c.setLineWidth(0.65 + r.next())
                    c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x - 4 + r.next() * 8, y: y + len)); c.strokePath()
                }
            }
        case "dogNose":
            s = draw(280, 220) { c in
                let p = CGMutablePath()
                p.move(to: CGPoint(x: 36, y: 158))
                p.addCurve(to: CGPoint(x: 244, y: 158), control1: CGPoint(x: 70, y: 206), control2: CGPoint(x: 210, y: 206))
                p.addCurve(to: CGPoint(x: 140, y: 30), control1: CGPoint(x: 262, y: 96), control2: CGPoint(x: 182, y: 34))
                p.addCurve(to: CGPoint(x: 36, y: 158), control1: CGPoint(x: 98, y: 34), control2: CGPoint(x: 18, y: 96))
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: rgb(0, 0, 0, 0.5))
                c.addPath(p); c.setFillColor(rgb(0.05, 0.04, 0.04)); c.fillPath()
                c.restoreGState()
                c.saveGState(); c.addPath(p); c.clip()
                radial(c, [rgb(0.42, 0.38, 0.37), rgb(0.095, 0.07, 0.065), rgb(0.018, 0.012, 0.012)],
                       at: CGPoint(x: 112, y: 164), r: 172, sy: 0.82)
                var r = Seeded(5)
                for _ in 0..<260 {
                    let x = r.next() * 280, y = r.next() * 220
                    c.setFillColor(rgb(1, 1, 1, 0.05 + r.next() * 0.05)); c.fillEllipse(in: CGRect(x: x, y: y, width: 3, height: 3))
                }
                for (x, rot) in [(CGFloat(96), CGFloat(0.35)), (184, -0.35)] {
                    c.saveGState(); c.translateBy(x: x, y: 92); c.rotate(by: rot)
                    c.setFillColor(rgb(0.22, 0.17, 0.16)); c.fillEllipse(in: CGRect(x: -31, y: -16, width: 62, height: 34))
                    c.setFillColor(rgb(0.005, 0.003, 0.003)); c.fillEllipse(in: CGRect(x: -24, y: -13, width: 48, height: 24))
                    c.setFillColor(rgb(1, 0.72, 0.65, 0.12)); c.fillEllipse(in: CGRect(x: -18, y: 3, width: 24, height: 6))
                    c.restoreGState()
                }
                c.restoreGState()
                radial(c, [rgb(1, 0.98, 0.96, 0.88), rgb(1, 0.98, 0.96, 0)], at: CGPoint(x: 102, y: 168), r: 42, sy: 0.55)
                c.setFillColor(rgb(1, 1, 1, 0.92)); c.fillEllipse(in: CGRect(x: 92, y: 171, width: 20, height: 10))
                c.setFillColor(rgb(1, 0.9, 0.86, 0.48)); c.fillEllipse(in: CGRect(x: 120, y: 158, width: 8, height: 5))
            }
        case "muzzle":
            s = draw(420, 300) { c in
                radial(c, [rgb(0.91, 0.72, 0.55, 0.28), rgb(0.84, 0.64, 0.47, 0.12), rgb(0.8, 0.59, 0.42, 0)],
                       at: CGPoint(x: 210, y: 148), r: 208, sy: 0.68)
                var r = Seeded(9)
                for side in [CGFloat(-1), 1] {
                    for k in 0..<12 {
                        let x = 210 + side * (54 + CGFloat(k % 4) * 22 + r.next() * 7), y = 108 + CGFloat(k / 4) * 24 + r.next() * 7
                        c.setFillColor(rgb(0.24, 0.14, 0.085, 0.22)); c.fillEllipse(in: CGRect(x: x, y: y, width: 4.5, height: 4.5))
                    }
                }
                for _ in 0..<180 {
                    let x = 58 + r.next() * 304, y = 82 + r.next() * 116
                    c.setStrokeColor(rgb(1, 0.88, 0.72, 0.07 + r.next() * 0.09)); c.setLineWidth(0.7)
                    c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x + (r.next() - 0.5) * 7, y: y + 5 + r.next() * 7)); c.strokePath()
                }
            }
        case "tongue":
            s = draw(220, 340) { c in
                let p = CGMutablePath()
                p.move(to: CGPoint(x: 28, y: 320)); p.addLine(to: CGPoint(x: 192, y: 320))
                p.addCurve(to: CGPoint(x: 110, y: 18), control1: CGPoint(x: 212, y: 160), control2: CGPoint(x: 178, y: 18))
                p.addCurve(to: CGPoint(x: 28, y: 320), control1: CGPoint(x: 42, y: 18), control2: CGPoint(x: 8, y: 160))
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: -5), blur: 12, color: rgb(0.3, 0, 0.05, 0.45))
                c.addPath(p); c.setFillColor(rgb(0.95, 0.4, 0.5)); c.fillPath()
                c.restoreGState()
                c.saveGState(); c.addPath(p); c.clip()
                gradient(c, [rgb(0.68, 0.16, 0.26), rgb(0.96, 0.42, 0.52), rgb(1, 0.56, 0.64)],
                         from: CGPoint(x: 0, y: 320), to: CGPoint(x: 0, y: 20))
                c.setShadow(offset: .zero, blur: 7, color: rgb(0.45, 0.035, 0.12, 0.72))
                c.setStrokeColor(rgb(0.58, 0.1, 0.21, 0.68)); c.setLineWidth(6); c.setLineCap(.round)
                c.move(to: CGPoint(x: 110, y: 318)); c.addCurve(to: CGPoint(x: 110, y: 116),
                                                               control1: CGPoint(x: 101, y: 250), control2: CGPoint(x: 117, y: 177)); c.strokePath()
                c.restoreGState()
                radial(c, [rgb(1, 0.98, 0.98, 0.62), rgb(1, 0.92, 0.94, 0)], at: CGPoint(x: 70, y: 170), r: 45, sy: 1.65)
                c.setStrokeColor(rgb(1, 0.86, 0.89, 0.38)); c.setLineWidth(3); c.setLineCap(.round)
                c.move(to: CGPoint(x: 52, y: 238)); c.addCurve(to: CGPoint(x: 61, y: 108),
                                                              control1: CGPoint(x: 42, y: 186), control2: CGPoint(x: 48, y: 137)); c.strokePath()
            }
        case "catEar", "bunnyEar":
            let bunny = name == "bunnyEar"
            let W: CGFloat = bunny ? 220 : 300, H: CGFloat = bunny ? 600 : 330
            s = draw(Int(W), Int(H)) { c in
                let p = CGMutablePath(), q = CGMutablePath()
                if bunny {
                    p.addEllipse(in: CGRect(x: 30, y: 24, width: W - 60, height: H - 48))
                    q.addEllipse(in: CGRect(x: 70, y: 70, width: W - 140, height: H - 170))
                } else {
                    p.move(to: CGPoint(x: 26, y: 30))
                    p.addCurve(to: CGPoint(x: 150, y: 304), control1: CGPoint(x: 40, y: 150), control2: CGPoint(x: 118, y: 300))
                    p.addCurve(to: CGPoint(x: 274, y: 30), control1: CGPoint(x: 182, y: 300), control2: CGPoint(x: 260, y: 150))
                    p.addCurve(to: CGPoint(x: 26, y: 30), control1: CGPoint(x: 190, y: 8), control2: CGPoint(x: 110, y: 8))
                    q.move(to: CGPoint(x: 78, y: 46))
                    q.addCurve(to: CGPoint(x: 150, y: 240), control1: CGPoint(x: 88, y: 130), control2: CGPoint(x: 130, y: 236))
                    q.addCurve(to: CGPoint(x: 222, y: 46), control1: CGPoint(x: 170, y: 236), control2: CGPoint(x: 212, y: 130))
                    q.addCurve(to: CGPoint(x: 78, y: 46), control1: CGPoint(x: 180, y: 34), control2: CGPoint(x: 120, y: 34))
                }
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: rgb(0, 0, 0, 0.4))
                c.addPath(p); c.setFillColor(bunny ? rgb(0.93, 0.91, 0.89) : rgb(0.5, 0.45, 0.42)); c.fillPath()
                c.restoreGState()
                if bunny {
                    fur(c, p, light: rgb(1, 1, 1), dark: rgb(0.78, 0.75, 0.72), top: rgb(1, 0.99, 0.98), bottom: rgb(0.85, 0.82, 0.8),
                        seed: 3, down: false)
                } else {
                    fur(c, p, light: rgb(0.72, 0.66, 0.6), dark: rgb(0.25, 0.22, 0.2), top: rgb(0.62, 0.56, 0.52),
                        bottom: rgb(0.4, 0.36, 0.33), seed: 4, down: false)
                }
                c.saveGState(); c.addPath(q); c.clip()
                gradient(c, [rgb(0.68, 0.27, 0.39), rgb(0.96, 0.58, 0.68), rgb(1, 0.82, 0.85)],
                         from: CGPoint(x: 0, y: 48), to: CGPoint(x: 0, y: H * 0.82))
                radial(c, [rgb(1, 0.86, 0.89, 0.72), rgb(0.78, 0.34, 0.47, 0.18), rgb(0.65, 0.22, 0.34, 0)],
                       at: CGPoint(x: W * 0.46, y: H * 0.55), r: W * 0.38, sy: bunny ? 2.5 : 1.7)
                c.restoreGState()
                c.addPath(q); c.setStrokeColor(rgb(1, 0.9, 0.92, 0.55)); c.setLineWidth(bunny ? 5 : 4); c.strokePath()
                var r = Seeded(bunny ? 21 : 22)
                c.setLineCap(.round)
                for _ in 0..<(bunny ? 90 : 110) {
                    let x = W / 2 + (r.next() - 0.5) * W * 0.78, y = 30 + r.next() * (bunny ? 42 : 34)
                    c.setStrokeColor(rgb(1, 0.98, 0.96, 0.3 + r.next() * 0.45)); c.setLineWidth(0.8 + r.next() * 1.4)
                    c.move(to: CGPoint(x: x, y: y))
                    c.addLine(to: CGPoint(x: x + (r.next() - 0.5) * 22, y: y + 18 + r.next() * (bunny ? 38 : 28))); c.strokePath()
                }
            }
        case "catNose":
            s = draw(220, 260) { c in
                // Pink nose on top, a soft "w" mouth line under it.
                let p = CGMutablePath()
                p.move(to: CGPoint(x: 40, y: 230))
                p.addCurve(to: CGPoint(x: 180, y: 230), control1: CGPoint(x: 70, y: 254), control2: CGPoint(x: 150, y: 254))
                p.addCurve(to: CGPoint(x: 110, y: 150), control1: CGPoint(x: 186, y: 200), control2: CGPoint(x: 132, y: 152))
                p.addCurve(to: CGPoint(x: 40, y: 230), control1: CGPoint(x: 88, y: 152), control2: CGPoint(x: 34, y: 200))
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: rgb(0.3, 0.05, 0.1, 0.45))
                c.addPath(p); c.setFillColor(rgb(0.95, 0.55, 0.62)); c.fillPath()
                c.restoreGState()
                c.saveGState(); c.addPath(p); c.clip()
                radial(c, [rgb(1, 0.72, 0.78), rgb(0.82, 0.38, 0.48)], at: CGPoint(x: 100, y: 228), r: 90)
                c.restoreGState()
                radial(c, [rgb(1, 1, 1, 0.8), rgb(1, 1, 1, 0)], at: CGPoint(x: 96, y: 228), r: 16)
                c.setStrokeColor(rgb(0.25, 0.15, 0.15, 0.75)); c.setLineWidth(5); c.setLineCap(.round)
                c.move(to: CGPoint(x: 110, y: 152)); c.addLine(to: CGPoint(x: 110, y: 108))
                c.addCurve(to: CGPoint(x: 52, y: 92), control1: CGPoint(x: 100, y: 84), control2: CGPoint(x: 70, y: 82))
                c.move(to: CGPoint(x: 110, y: 108))
                c.addCurve(to: CGPoint(x: 168, y: 92), control1: CGPoint(x: 120, y: 84), control2: CGPoint(x: 150, y: 82))
                c.strokePath()
            }
        case "whiskers":
            s = draw(1000, 320) { c in
                c.setLineCap(.round)
                let roots: [(CGFloat, CGFloat)] = [(-1, 0.42), (0, 0.04), (1, -0.38)]
                for side in [CGFloat(-1), 1] {
                    for (k, bend) in roots {
                        let o = CGPoint(x: 500 + side * 120, y: 160 + k * 26)
                        let e = CGPoint(x: 500 + side * 480, y: 160 + k * 70 + bend * 20)
                        let m = CGPoint(x: (o.x + e.x) / 2, y: (o.y + e.y) / 2 + 26)
                        c.saveGState()
                        c.setShadow(offset: CGSize(width: 0, height: -2), blur: 4, color: rgb(0, 0, 0, 0.6))
                        c.setStrokeColor(rgb(1, 1, 1, 0.92)); c.setLineWidth(3.2)
                        c.move(to: o); c.addQuadCurve(to: e, control: m); c.strokePath()
                        c.restoreGState()
                        c.setFillColor(rgb(0.25, 0.18, 0.15, 0.6)); c.fillEllipse(in: CGRect(x: o.x - 5, y: o.y - 5, width: 10, height: 10))
                    }
                }
            }
        case "blush":
            s = draw(200, 140) { c in
                radial(c, [rgb(1, 0.45, 0.55, 0.42), rgb(1, 0.45, 0.55, 0)], at: CGPoint(x: 100, y: 70), r: 96, sy: 0.7)
            }
        case "teeth":
            s = draw(200, 150) { c in
                for x in [CGFloat(22), 102] {
                    let p = CGMutablePath()
                    p.addRoundedRect(in: CGRect(x: x, y: 12, width: 76, height: 128), cornerWidth: 18, cornerHeight: 18)
                    c.saveGState()
                    c.setShadow(offset: CGSize(width: 0, height: -3), blur: 6, color: rgb(0, 0, 0, 0.35))
                    c.addPath(p); c.setFillColor(rgb(0.99, 0.98, 0.94)); c.fillPath()
                    c.restoreGState()
                    c.saveGState(); c.addPath(p); c.clip()
                    gradient(c, [rgb(0.86, 0.84, 0.78), rgb(1, 1, 0.97)], from: CGPoint(x: 0, y: 12), to: CGPoint(x: 0, y: 90))
                    c.restoreGState()
                    c.addPath(p); c.setStrokeColor(rgb(0.6, 0.58, 0.55)); c.setLineWidth(2); c.strokePath()
                }
            }
        case "shades":
            s = draw(800, 220) { c in
                c.setFillColor(rgb(0.02, 0.02, 0.02))
                c.fill(CGRect(x: 0, y: 160, width: 800, height: 40))
                for x in [CGFloat(60), 440] {
                    let p = CGMutablePath(); p.addRoundedRect(in: CGRect(x: x, y: 20, width: 300, height: 170), cornerWidth: 50, cornerHeight: 50)
                    c.addPath(p); c.fillPath()
                }
                c.setFillColor(rgb(0.27, 0.84, 0.17, 0.85))
                c.fill(CGRect(x: 110, y: 130, width: 70, height: 18)); c.fill(CGRect(x: 490, y: 130, width: 70, height: 18))
            }
        case "crown":
            s = draw(600, 340) { c in
                c.setFillColor(rgb(1, 0.78, 0.15))
                c.move(to: CGPoint(x: 20, y: 20)); c.addLine(to: CGPoint(x: 20, y: 250)); c.addLine(to: CGPoint(x: 150, y: 130))
                c.addLine(to: CGPoint(x: 300, y: 320)); c.addLine(to: CGPoint(x: 450, y: 130)); c.addLine(to: CGPoint(x: 580, y: 250))
                c.addLine(to: CGPoint(x: 580, y: 20)); c.fillPath()
                for (x, col) in [(CGFloat(150), rgb(0.9, 0.1, 0.2)), (300, rgb(0.27, 0.84, 0.17)), (450, rgb(0.2, 0.4, 1))] {
                    c.setFillColor(col); c.fillEllipse(in: CGRect(x: x - 30, y: 60, width: 60, height: 60))
                }
            }
        case "drop":
            s = draw(80, 120) { c in
                c.setFillColor(rgb(0.45, 0.75, 1, 0.85))
                c.move(to: CGPoint(x: 40, y: 118)); c.addCurve(to: CGPoint(x: 40, y: 4), control1: CGPoint(x: -30, y: 30), control2: CGPoint(x: 10, y: 4))
                c.addCurve(to: CGPoint(x: 40, y: 118), control1: CGPoint(x: 70, y: 4), control2: CGPoint(x: 110, y: 30)); c.fillPath()
                c.setFillColor(rgb(1, 1, 1, 0.8)); c.fillEllipse(in: CGRect(x: 22, y: 30, width: 14, height: 22))
            }
        case _ where name.hasPrefix("confetti-"):
            let palette: [CGColor] = [rgb(0.27, 0.84, 0.17), rgb(1, 0.27, 0.33), rgb(1, 0.8, 0.1),
                                      rgb(0.2, 0.6, 1), rgb(0.9, 0.3, 0.9), rgb(1, 1, 1)]
            let k = Int(name.dropFirst(9)) ?? 0
            s = draw(40, 20) { c in c.setFillColor(palette[k % palette.count]); c.fill(CGRect(x: 0, y: 0, width: 40, height: 20)) }
        default: // emoji
            s = emoji(name)
        }
        sprites[name] = s
        return s
    }

    private func emoji(_ text: String) -> CIImage {
        let size: CGFloat = 160
        return draw(Int(size * 1.25), Int(size * 1.25)) { c in
            let font = CTFontCreateWithName("AppleColorEmoji" as CFString, size, nil)
            let attr = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let line = CTLineCreateWithAttributedString(attr)
            c.textPosition = CGPoint(x: size * 0.1, y: size * 0.28)
            CTLineDraw(line, c)
        }
    }

    /// Puts a sprite with its anchor (fractions of its size) at `p`, `width` pixels wide, turned by `angle`.
    private func place(_ img: CIImage, _ name: String, anchor: CGPoint, at p: CGPoint, width: CGFloat, angle: CGFloat,
                       alpha: CGFloat = 1, flip: Bool = false, stretch: CGFloat = 1) -> CIImage {
        var s = sprite(name)
        let e = s.extent
        guard e.width > 0 else { return img }
        let k = width / e.width
        s = s.transformed(by: CGAffineTransform(translationX: -e.width * anchor.x, y: -e.height * anchor.y)
            .concatenating(CGAffineTransform(scaleX: flip ? -k : k, y: k * stretch))
            .concatenating(CGAffineTransform(rotationAngle: angle))
            .concatenating(CGAffineTransform(translationX: p.x, y: p.y)))
        if alpha < 0.99 {
            s = s.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
        }
        return s.composited(over: img)
    }

    /// How far the mouth is open, 0 (shut) to 1 (wide), in face units.
    private func mouthOpen(_ f: FaceInfo) -> CGFloat {
        let l = f.innerLips.map { f.local($0) }
        guard let lo = l.map(\.y).min(), let hi = l.map(\.y).max() else { return 0 }
        return min(1, max(0, (hi - lo - 0.1) / 0.4))
    }

    /// Springs that make ears swing when the head moves, like a real floppy ear.
    private struct EarSpring { var roll: CGFloat = 0, rollV: CGFloat = 0, lift: CGFloat = 0, liftV: CGFloat = 0
                               var lastAngle: CGFloat?, lastY: CGFloat? }
    private var ears = EarSpring()

    private func stepEars(_ f: FaceInfo, dt: CGFloat) {
        let dt = max(0.001, min(0.05, dt))
        let y = f.eyeMid.y / f.unit
        if let la = ears.lastAngle, let ly = ears.lastY {
            var da = f.angle - la; if da > .pi { da -= 2 * .pi }; if da < -.pi { da += 2 * .pi }
            ears.rollV -= da * 18          // ears lag behind a head turn
            ears.liftV += (y - ly) * 3.5   // and flap open when the head bobs
        }
        ears.lastAngle = f.angle; ears.lastY = y
        for _ in 0..<2 {
            let h = dt / 2
            ears.rollV += (-ears.roll * 110 - ears.rollV * 9) * h; ears.roll += ears.rollV * h
            ears.liftV += (-ears.lift * 110 - ears.liftV * 9) * h; ears.lift += ears.liftV * h
        }
        ears.roll = max(-0.6, min(0.6, ears.roll)); ears.lift = max(-0.5, min(0.5, ears.lift))
    }

    /// Makes the eyes a little bigger, the way pet lenses do.
    private func cuteEyes(_ img: CIImage, _ f: FaceInfo, amount: CGFloat) -> CIImage {
        var o = img
        for e in [f.leftEye, f.rightEye] where e.count >= 4 {
            let c = centroid(e)
            o = o.applyingFilter("CIBumpDistortion", parameters: [kCIInputCenterKey: CIVector(x: c.x, y: c.y),
                                                                  kCIInputRadiusKey: f.unit * 0.33, kCIInputScaleKey: amount])
        }
        return o.cropped(to: img.extent)
    }

    private func skin(_ img: CIImage, _ f: FaceInfo, _ kind: String, dt: CGFloat, first: Bool) -> CIImage {
        var o = img
        let a = f.angle, d = f.unit
        let t = CGFloat(Date().timeIntervalSince(t0))
        let nose: CGPoint = {
            let l = f.nose.map { f.local($0) }
            guard !l.isEmpty else { return f.at(0, -0.75) }
            return f.at(l.map(\.x).reduce(0, +) / CGFloat(l.count), (l.map(\.y).min() ?? -0.83) + 0.08)
        }()
        let open = mouthOpen(f)
        let upperLip = f.outerLips.isEmpty ? f.at(0, -1.05)
            : f.at(f.local(centroid(f.outerLips)).x, f.outerLips.map { f.local($0).y }.max() ?? -1.05)
        let mouth = f.innerLips.isEmpty ? f.at(0, -1.25) : centroid(f.innerLips)
        // A turned head shows less of the far side.
        let near = max(0.6, min(1.3, 1 + f.yaw * 0.6)), far = max(0.6, min(1.3, 1 - f.yaw * 0.6))
        if first { stepEars(f, dt: dt) }
        let sway = first ? ears.roll : 0, lift = first ? ears.lift : 0
        let idle = 0.025 * sin(t * 2.1)
        switch kind {
        case "dog":
            o = cuteEyes(o, f, amount: 0.2)
            o = place(o, "muzzle", anchor: CGPoint(x: 0.5, y: 0.52), at: f.at(f.local(nose).x, f.local(nose).y - 0.16),
                      width: d * 1.48, angle: a, alpha: 0.74)
            if open > 0.05 {
                o = place(o, "tongue", anchor: CGPoint(x: 0.5, y: 0.95), at: mouth, width: d * 0.5, angle: a + 0.04 * sin(t * 7),
                          stretch: 0.55 + open * 0.75)
            }
            o = place(o, "dogEar", anchor: CGPoint(x: 0.82, y: 0.2), at: f.at(-0.74, 0.8), width: d * 1.18 * near,
                      angle: a + 0.08 + sway - lift * 0.35 + idle)
            o = place(o, "dogEar", anchor: CGPoint(x: 0.82, y: 0.2), at: f.at(0.74, 0.8), width: d * 1.18 * far,
                      angle: a - 0.08 + sway + lift * 0.35 - idle, flip: true)
            o = place(o, "dogNose", anchor: CGPoint(x: 0.5, y: 0.55), at: nose, width: d * 0.62, angle: a)
        case "cat":
            o = cuteEyes(o, f, amount: 0.18)
            for side in [CGFloat(-1), 1] {
                o = place(o, "blush", anchor: CGPoint(x: 0.5, y: 0.5), at: f.at(side * 0.95, -0.78), width: d * 0.75, angle: a)
            }
            o = place(o, "catEar", anchor: CGPoint(x: 0.5, y: 0.1), at: f.at(-0.64, 1.08), width: d * 0.9 * near,
                      angle: a + 0.16 + sway * 0.4 + idle * 0.5)
            o = place(o, "catEar", anchor: CGPoint(x: 0.5, y: 0.1), at: f.at(0.64, 1.08), width: d * 0.9 * far,
                      angle: a - 0.16 + sway * 0.4 - idle * 0.5, flip: true)
            o = place(o, "whiskers", anchor: CGPoint(x: 0.5, y: 0.5), at: f.at(f.local(nose).x, f.local(nose).y - 0.2),
                      width: d * 2.7, angle: a + 0.02 * sin(t * 3))
            o = place(o, "catNose", anchor: CGPoint(x: 0.5, y: 0.84), at: nose, width: d * 0.42, angle: a)
        case "bunny":
            o = cuteEyes(o, f, amount: 0.18)
            for side in [CGFloat(-1), 1] {
                o = place(o, "blush", anchor: CGPoint(x: 0.5, y: 0.5), at: f.at(side * 0.95, -0.78), width: d * 0.7, angle: a)
            }
            o = place(o, "bunnyEar", anchor: CGPoint(x: 0.5, y: 0.07), at: f.at(-0.36, 1.16), width: d * 0.58 * near,
                      angle: a + 0.1 + sway * 0.8 + lift * 0.5 + idle)
            o = place(o, "bunnyEar", anchor: CGPoint(x: 0.5, y: 0.07), at: f.at(0.36, 1.16), width: d * 0.58 * far,
                      angle: a - 0.1 + sway * 0.8 - lift * 0.5 - idle, flip: true)
            if open > 0.05 { o = place(o, "teeth", anchor: CGPoint(x: 0.5, y: 0.95), at: upperLip, width: d * 0.42, angle: a) }
            o = place(o, "catNose", anchor: CGPoint(x: 0.5, y: 0.84), at: nose, width: d * 0.34, angle: a)
        case "shades":
            o = place(o, "shades", anchor: CGPoint(x: 0.5, y: 0.5), at: f.at(0, -0.02), width: d * 2.15, angle: a)
        case "crown":
            o = place(o, "crown", anchor: CGPoint(x: 0.5, y: 0.05), at: f.at(0, 1.35), width: d * 1.9, angle: a)
        default: break
        }
        return o
    }

    // MARK: reactions

    private let reaction: [String: [String]] = ["heart": ["❤️", "💖", "💕"], "thumbs": ["👍", "🎉"],
                                                "peace": ["✌️", "✨"], "rock": ["🤘", "🔥"],
                                                "wave": ["👋", "👋", "✨"], "clap": ["👏", "👏", "✨"]]

    private func spawn(_ name: String, at p: CGPoint, ext: CGRect) {
        let now = Date()
        if name == "confetti" { confettiBurst(ext: ext, now: now); return }
        let burst = name != "heart"
        if burst, let c = cooldown[name], now < c { return }
        let list = reaction[name] ?? ["✨"]
        let n = burst ? 10 : 2
        for _ in 0..<n {
            let sp = list.randomElement()!
            let ang = CGFloat.random(in: (CGFloat.pi * 0.25)...(CGFloat.pi * 0.75))
            let speed = CGFloat.random(in: 180...420)
            particles.append(Particle(sprite: sp, p: p, v: CGPoint(x: cos(ang) * speed * (burst ? 1.2 : 0.5), y: sin(ang) * speed),
                                      size: CGFloat.random(in: 70...130), rot: 0, spin: CGFloat.random(in: -1.5...1.5),
                                      life: 0, maxLife: CGFloat.random(in: 1.4...2.4), gravity: burst ? -260 : 40))
        }
        if burst { cooldown[name] = now.addingTimeInterval(1.2) }
        if particles.count > 120 { particles.removeFirst(particles.count - 120) }
    }

    private func tears(_ f: FaceInfo) {
        guard frameNo % 5 == 0 else { return }
        for eye in [f.leftEye, f.rightEye] where !eye.isEmpty {
            let low = eye.min { f.local($0).y < f.local($1).y } ?? centroid(eye)
            let down = CGPoint(x: sin(f.angle), y: -cos(f.angle))
            particles.append(Particle(sprite: "drop", p: low, v: CGPoint(x: down.x * 60, y: down.y * 60),
                                      size: f.unit * 0.16, rot: f.angle, spin: 0, life: 0, maxLife: 1.6, gravity: -120))
        }
    }

    private func drawParticles(_ img: CIImage, dt: CGFloat, ext: CGRect) -> CIImage {
        guard !particles.isEmpty else { return img }
        var o = img
        var keep: [Particle] = []
        for var q in particles {
            q.life += dt
            guard q.life < q.maxLife else { continue }
            q.v.y += q.gravity * dt
            q.p.x += q.v.x * dt; q.p.y += q.v.y * dt
            q.rot += q.spin * dt
            guard ext.insetBy(dx: -200, dy: -200).contains(q.p) else { continue }
            let fade = min(1, (q.maxLife - q.life) / 0.4) * min(1, q.life / 0.12)
            o = place(o, q.sprite, anchor: CGPoint(x: 0.5, y: 0.5), at: q.p, width: q.size, angle: q.rot, alpha: fade)
            keep.append(q)
        }
        particles = keep
        return o
    }

    private func debugOverlay(_ img: CIImage, _ fs: [FaceInfo], _ gesture: String) -> CIImage {
        var o = img
        for f in fs {
            let b = f.box
            let line = CIImage(color: CIColor(red: 0.27, green: 0.84, blue: 0.17))
            for r in [CGRect(x: b.minX, y: b.minY, width: b.width, height: 4), CGRect(x: b.minX, y: b.maxY - 4, width: b.width, height: 4),
                      CGRect(x: b.minX, y: b.minY, width: 4, height: b.height), CGRect(x: b.maxX - 4, y: b.minY, width: 4, height: b.height)] {
                o = line.cropped(to: r).composited(over: o)
            }
        }
        return o
    }

    // MARK: subject tracking

    /// Follows the main subject: crops toward the faces and eases back to the full view when nobody is there.
    private func framing(_ img: CIImage, _ s: FXSettings, faces: [FaceInfo], ext: CGRect) -> CIImage {
        guard s.frame else { crop = nil; return img }
        let aspect = ext.width / ext.height
        var target = ext
        if !faces.isEmpty {
            lastFaceSeen = Date()
            let u = faces.dropFirst().reduce(faces[0].box) { $0.union($1.box) }
            var h = max(ext.height / CGFloat(max(1, s.frameZoom)), u.height * 2.6)
            h = min(h, ext.height)
            let w = h * aspect
            var x = u.midX - w / 2, y = u.midY - h * 0.58
            x = min(max(x, ext.minX), ext.maxX - w); y = min(max(y, ext.minY), ext.maxY - h)
            target = CGRect(x: x, y: y, width: w, height: h)
        } else if Date().timeIntervalSince(lastFaceSeen) < 1.5, let c = crop {
            target = c
        }
        var c = crop ?? ext
        let moveBig = abs(target.midX - c.midX) > ext.width * 0.02 || abs(target.midY - c.midY) > ext.height * 0.02
            || abs(target.width - c.width) > ext.width * 0.02
        if moveBig {
            let k: CGFloat = 0.07
            c = CGRect(x: lerp(c.minX, target.minX, k), y: lerp(c.minY, target.minY, k),
                       width: lerp(c.width, target.width, k), height: lerp(c.height, target.height, k))
        }
        crop = c
        let k = ext.width / c.width
        return img.cropped(to: c)
            .transformed(by: CGAffineTransform(translationX: -c.minX, y: -c.minY).concatenating(CGAffineTransform(scaleX: k, y: k)))
    }
}

// MARK: style extras: nudge, frames, motion gestures, skin metrics

extension FXEngine {
    /// Wave (an open hand swung side to side) and clap (two hands meeting after being apart).
    fileprivate func motions(_ hands: [Hand], _ s: FXSettings) -> [(String, CGPoint)] {
        var out: [(String, CGPoint)] = []
        let now = Date()
        if s.wave, hands.count == 1, let h = hands.first, h.open, let w = h.j[.wrist] {
            waveTrail.append((w.x, now))
            waveTrail.removeAll { now.timeIntervalSince($0.t) > 1.6 }
            // Count direction changes that each travel at least half a hand.
            var turns = 0, dir: CGFloat = 0, anchor = waveTrail.first?.x ?? w.x
            for p in waveTrail.dropFirst() {
                let d = p.x - anchor
                guard abs(d) > h.size * 0.5 else { continue }
                if dir != 0, d.sign != dir.sign { turns += 1 }
                dir = d; anchor = p.x
            }
            if turns >= 2 { out.append(("wave", h.j[.middleTip] ?? w)); waveTrail.removeAll() }
        } else if !waveTrail.isEmpty, now.timeIntervalSince(waveTrail.last!.t) > 0.6 {
            waveTrail.removeAll()
        }
        if s.clap, hands.count == 2, let a = hands[0].j[.middleMCP], let b = hands[1].j[.middleMCP] {
            let k = (hands[0].size + hands[1].size) / 2, d = dist(a, b)
            if d > k * 2.2 { handsApart = true }
            else if handsApart, d < k * 0.9 { handsApart = false; out.append(("clap", mid(a, b))) }
        } else { handsApart = false }
        return out
    }

    fileprivate func confettiBurst(ext: CGRect, now: Date) {
        if let c = cooldown["confetti"], now < c { return }
        for i in 0..<70 {
            particles.append(Particle(sprite: "confetti-\(i % 6)",
                                      p: CGPoint(x: CGFloat.random(in: ext.minX...ext.maxX), y: ext.maxY + CGFloat.random(in: 0...160)),
                                      v: CGPoint(x: CGFloat.random(in: -60...60), y: CGFloat.random(in: -220 ... -60)),
                                      size: CGFloat.random(in: 18...34), rot: CGFloat.random(in: 0...6.28),
                                      spin: CGFloat.random(in: -6...6), life: 0, maxLife: CGFloat.random(in: 2.4...3.4), gravity: -120))
        }
        cooldown["confetti"] = now.addingTimeInterval(2.5)
        if particles.count > 160 { particles.removeFirst(particles.count - 160) }
    }

    /// Nudge: a short, fading shake of the whole picture (zoomed a little so no edge shows).
    fileprivate func shake(_ img: CIImage, ext: CGRect, now: Date) -> CIImage {
        let left = shakeUntil.timeIntervalSince(now)
        guard left > 0 else { return img }
        let t = CGFloat(0.8 - left), fade = CGFloat(left / 0.8)
        let amp = ext.width * 0.022 * fade
        let dx = amp * sin(t * 70), dy = amp * 0.6 * sin(t * 53 + 1)
        let z: CGFloat = 1.06
        let zoom = CGAffineTransform(translationX: -ext.midX, y: -ext.midY).concatenating(CGAffineTransform(scaleX: z, y: z))
            .concatenating(CGAffineTransform(translationX: ext.midX + dx, y: ext.midY + dy))
        return img.transformed(by: zoom).cropped(to: ext)
    }

    /// Frame overlays, drawn once per size and kept.
    fileprivate func overlay(_ name: String, ext: CGRect) -> CIImage {
        let key = "overlay-\(name)-\(Int(ext.width))x\(Int(ext.height))"
        if let o = scenes[key] { return o }
        let w = Int(ext.width), h = Int(ext.height), W = CGFloat(w), H = CGFloat(h)
        let u = min(W, H) / 100
        let img = draw(w, h) { c in
            let full = CGRect(x: 0, y: 0, width: W, height: H)
            switch name {
            case "neon":
                c.setShadow(offset: .zero, blur: u * 3, color: rgb(0.27, 0.84, 0.17, 1))
                c.setStrokeColor(rgb(0.27, 0.84, 0.17)); c.setLineWidth(u * 1.4)
                c.addPath(CGPath(roundedRect: full.insetBy(dx: u * 3, dy: u * 3), cornerWidth: u * 4, cornerHeight: u * 4, transform: nil))
                c.strokePath()
                c.setStrokeColor(rgb(0.64, 1, 0.58, 0.9)); c.setLineWidth(u * 0.4)
                c.addPath(CGPath(roundedRect: full.insetBy(dx: u * 3, dy: u * 3), cornerWidth: u * 4, cornerHeight: u * 4, transform: nil))
                c.strokePath()
            case "film":
                let bar = u * 9
                c.setFillColor(rgb(0.04, 0.04, 0.04)); c.fill(CGRect(x: 0, y: 0, width: W, height: bar)); c.fill(CGRect(x: 0, y: H - bar, width: W, height: bar))
                c.setFillColor(rgb(0.93, 0.9, 0.82))
                var x = u * 2
                while x < W {
                    for y in [bar * 0.3, H - bar * 0.7] {
                        c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: u * 3, height: bar * 0.4), cornerWidth: u * 0.6, cornerHeight: u * 0.6, transform: nil))
                    }
                    x += u * 6
                }
                c.fillPath()
            case "polaroid":
                c.setFillColor(rgb(0.97, 0.96, 0.93))
                c.addRect(full); c.addRect(CGRect(x: u * 5, y: u * 16, width: W - u * 10, height: H - u * 21))
                c.fillPath(using: .evenOdd)
            case "gold":
                c.saveGState()
                c.addRect(full); c.addRect(full.insetBy(dx: u * 4, dy: u * 4)); c.clip(using: .evenOdd)
                gradient(c, [rgb(0.55, 0.4, 0.1), rgb(1, 0.86, 0.45), rgb(0.6, 0.44, 0.12), rgb(0.95, 0.8, 0.4)],
                         from: .zero, to: CGPoint(x: W, y: H))
                c.restoreGState()
                c.setStrokeColor(rgb(1, 0.9, 0.6, 0.8)); c.setLineWidth(u * 0.3); c.stroke(full.insetBy(dx: u * 5.2, dy: u * 5.2))
            case "hearts":
                let font = CTFontCreateWithName("AppleColorEmoji" as CFString, u * 7, nil)
                var r = Seeded(7)
                func heart(_ p: CGPoint) {
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: ["💖", "💕", "❤️", "💗"][Int(r.next() * 4) % 4],
                        attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
                    c.textPosition = CGPoint(x: p.x - u * 3.5, y: p.y - u * 3); CTLineDraw(line, c)
                }
                var x = u * 2
                while x < W { heart(CGPoint(x: x, y: u * 4)); heart(CGPoint(x: x + u * 4, y: H - u * 4)); x += u * 9 }
                var y = u * 12
                while y < H - u * 8 { heart(CGPoint(x: u * 4, y: y)); heart(CGPoint(x: W - u * 4, y: y + u * 4)); y += u * 9 }
            default: break
            }
        }
        scenes[key] = img
        return img
    }

    /// Cosmetic skin estimates, 0 to 100, from the camera picture: fine texture on the cheeks, lines on the
    /// forehead and beside the eyes, red spots on the cheeks, and a "look age" (AgeModel). Light, focus and
    /// make-up all change them. Never a diagnosis; the numbers stay in memory and go only to Kiyo Studio.
    fileprivate func measureSkin(_ img: CIImage, _ f: FaceInfo) {
        let ext = img.extent
        let r = f.unit * 0.28
        func box(_ u: CGFloat, _ v: CGFloat, _ s: CGFloat = 1) -> CGRect {
            let p = f.at(u, v); return CGRect(x: p.x - r * s, y: p.y - r * s * 0.7, width: r * 2 * s, height: r * 1.4 * s).intersection(ext)
        }
        let cheeks = [box(-0.55, -0.75), box(0.55, -0.75)]
        let lines = [box(0, 0.75, 1.3), box(-0.95, 0.05, 0.7), box(0.95, 0.05, 0.7)]
        guard cheeks.allSatisfy({ $0.width > 8 && $0.height > 8 }) else { return }
        let gray = img.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        func highPass(_ i: CIImage, _ sigma: CGFloat) -> CIImage {
            i.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey:
                i.clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: ext)])
        }
        func mean(_ i: CIImage, _ rects: [CGRect]) -> Double {
            var sum = 0.0, n = 0.0
            for rc in rects where rc.width > 4 && rc.height > 4 {
                let avg = i.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rc)])
                var px = [Float](repeating: 0, count: 4)
                measure.render(avg, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                               format: .RGBAf, colorSpace: nil)
                sum += Double(px[0]); n += 1
            }
            return n > 0 ? sum / n : 0
        }
        let fine = mean(highPass(gray, f.unit * 0.012), cheeks)
        let coarse = mean(highPass(gray, f.unit * 0.04), lines)
        // Redness: how much red beats green and blue, then how spotty it is.
        let red = img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: -0.5, z: -0.5, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0)])
        let spots = mean(highPass(red, f.unit * 0.03), cheeks)
        func score(_ v: Double, _ lo: Double, _ hi: Double) -> Double { max(0, min(100, (v - lo) / (hi - lo) * 100)) }
        var next: [String: Double] = ["texture": score(fine, 0.006, 0.05), "wrinkles": score(coarse, 0.01, 0.07),
                                      "acne": score(spots, 0.004, 0.04)]
        // Look age: Vision feature print of a level face crop, read out with weights fitted on FairFace
        // (AgeModel.swift). Held-out FairFace MAE: 13.7 years with the old wrinkle formula, 7.5 with this; see extras/age-bench.
        next["age"] = AgeModel.estimate(img, eyeA: f.eyeA, eyeB: f.eyeB, faceWidth: f.box.width, ctx: measure)
        lock.lock()
        for (k, v) in next { skinScores[k] = ((skinScores[k].map { $0 * 0.8 + v * 0.2 } ?? v) * 10).rounded() / 10 }
        lock.unlock()
    }
}
