// Kiyo Studio: pick any camera as the Kiyo Pro source, and test cameras the way webcam test pages do.
// Frames are measured in memory (AVFoundation, Core Image, Accelerate) and never saved or sent anywhere.
import Foundation
import AVFoundation
import Accelerate
import CoreImage
import SwiftUI

// MARK: cameras

enum CamList {
    /// Every physical camera: USB, built-in and Continuity Camera. Never Kiyo Pro itself, so the feed cannot loop.
    static func physical() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
            // By our device ID, not by name: a real "Razer Kiyo Pro" must stay pickable as a Source.
            .filter { $0.uniqueID != kiyoDeviceUID && $0.modelID != "Kiyo Pro" }
    }

    static func sourceID(_ d: AVCaptureDevice) -> String { "uid:" + d.uniqueID }
    static func isKiyo(_ d: AVCaptureDevice) -> Bool { d.modelID.contains("VendorID_5426") }

    /// USB "vid:pid" in hex ("1532:0e03"), the id kiyoctl lists, read from the AVFoundation model ID.
    static func usbID(_ d: AVCaptureDevice) -> String? {
        func num(_ key: String) -> Int? {
            guard let r = d.modelID.range(of: key + "_") else { return nil }
            return Int(d.modelID[r.upperBound...].prefix { $0.isNumber })
        }
        guard let v = num("VendorID"), let p = num("ProductID") else { return nil }
        return String(format: "%04x:%04x", v, p)
    }

    static func kind(_ d: AVCaptureDevice) -> String {
        switch d.deviceType {
        case .continuityCamera: return "Continuity Camera"
        case .builtInWideAngleCamera: return "Built-in"
        default: return "USB"
        }
    }

    /// The camera Kiyo Pro films with for a saved source, the same rule the camera extension uses.
    static func resolve(_ source: String, in list: [AVCaptureDevice]) -> (device: AVCaptureDevice?, fellBack: Bool) {
        if source.hasPrefix("uid:") {
            if let d = list.first(where: { sourceID($0) == source }) { return (d, false) }
        } else {
            let p = source.split(separator: ":").compactMap { Int($0, radix: 16) }
            if p.count == 2, let d = list.first(where: { $0.modelID.contains("VendorID_\(p[0]) ") && $0.modelID.hasSuffix("ProductID_\(p[1])") }) {
                return (d, false)
            }
            if source.isEmpty { return (list.first(where: isKiyo) ?? list.first, false) }
        }
        return (list.first(where: isKiyo) ?? list.first, true)
    }

    static func fourCC(_ f: FourCharCode) -> String {
        let b = [24, 16, 8, 0].map { UInt8((f >> $0) & 0xff) }
        return String(bytes: b, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "?"
    }
}

extension StudioModel {
    /// Picks the Kiyo Pro source and remembers it in the current profile right away (other unsaved edits stay unsaved).
    func pickSource(_ id: String) {
        fx.source = id
        var s = saved; s.source = id; saved = s
        let name = profile
        DispatchQueue.global(qos: .utility).async { Profiles.save(name, fx: s) }
    }
}

// MARK: measurements

struct CamMetrics: Codable, Equatable {
    var name = "", model = "", kind = ""
    var fps = 0.0, drops = 0, dropRate = 0.0
    var width = 0, height = 0
    var pixelFormat = ""
    var rawMbps = 0.0, jpegMbps = 0.0
    var pngKB = 0.0, jpegKB = 0.0
    var uniqueColors = 0
    var avgR = 0.0, avgG = 0.0, avgB = 0.0
    var lightness = 0.0, luminosity = 0.0, brightness = 0.0   // 0...100 %
    var hue = 0.0, saturation = 0.0                           // degrees, %
    var noise = 0.0                                           // sigma in 0...255 levels
    var score = 0.0
    var cpuPct = 0.0                                          // this app's CPU while testing (compare only)

    var megapixels: Double { Double(width * height) / 1_000_000 }
    var aspect: String {
        guard width > 0, height > 0 else { return "-" }
        func g(_ a: Int, _ b: Int) -> Int { b == 0 ? a : g(b, a % b) }
        let d = g(width, height)
        return "\(width / d):\(height / d) (\(String(format: "%.2f", Double(width) / Double(height))))"
    }

    static let formula = "SCORE = 25·min(MP/2.07,1) + 25·min(fps/30,1)·(1−drop rate) + 20·max(0,1−noise/8) + 15·(1−2·|luminosity−50%|) + 15·min(colors/250k,1)"

    mutating func rescore() {
        let r = min(megapixels / 2.07, 1)
        let f = min(fps / 30, 1) * (1 - dropRate)
        let n = max(0, 1 - noise / 8)
        let e = max(0, 1 - abs(luminosity / 100 - 0.5) * 2)
        let c = min(Double(uniqueColors) / 250_000, 1)
        score = 100 * (0.25 * r + 0.25 * f + 0.20 * n + 0.15 * e + 0.15 * c)
    }

    /// Average of several one-second samples (the camera's own name, size and format come from the last one).
    static func mean(_ s: [CamMetrics]) -> CamMetrics {
        guard var m = s.last else { return CamMetrics() }
        let n = Double(s.count)
        func av(_ k: KeyPath<CamMetrics, Double>) -> Double { s.map { $0[keyPath: k] }.reduce(0, +) / n }
        m.fps = av(\.fps); m.rawMbps = av(\.rawMbps); m.jpegMbps = av(\.jpegMbps)
        m.pngKB = av(\.pngKB); m.jpegKB = av(\.jpegKB)
        m.uniqueColors = Int(s.map { Double($0.uniqueColors) }.reduce(0, +) / n)
        m.avgR = av(\.avgR); m.avgG = av(\.avgG); m.avgB = av(\.avgB)
        m.lightness = av(\.lightness); m.luminosity = av(\.luminosity); m.brightness = av(\.brightness)
        m.saturation = av(\.saturation); m.noise = av(\.noise)
        // Hue is an angle: average it on the circle.
        let x = s.map { cos($0.hue * .pi / 180) }.reduce(0, +), y = s.map { sin($0.hue * .pi / 180) }.reduce(0, +)
        m.hue = (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        m.rescore()
        return m
    }
}

/// Opens one camera on its own session and measures it once a second. Nothing is stored.
final class CameraTester: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var metrics: CamMetrics?
    @Published var running = false
    @Published var deviceID = ""
    @Published var stalled = false   // running, but no frame came in 4 s
    var onSample: ((CamMetrics) -> Void)?

    private let session = AVCaptureSession()
    private let capQ = DispatchQueue(label: "kiyo.test.capture")
    private let anQ = DispatchQueue(label: "kiyo.test.analyse", qos: .utility)
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var base = CamMetrics()
    private var times: [Double] = []       // frame times of the last 2 s
    private var gaps: [Double] = []        // the last 30 frame intervals
    private var lastPTS = -1.0, lastAnalysis = -1.0
    private var frames = 0, drops = 0
    private var busy = false
    private var bits = [UInt64](repeating: 0, count: 1 << 18)   // one bit per 24-bit colour

    /// Cameras that sent no frame in their default format this run: later tests open them raw right away.
    static var needsRaw = Set<String>()

    func start(_ dev: AVCaptureDevice, raw wantRaw: Bool = false) {
        let raw = wantRaw || Self.needsRaw.contains(dev.uniqueID)
        capQ.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }
            self.session.outputs.forEach { self.session.removeOutput($0) }
            self.session.sessionPreset = .high   // a 1080p preset left from the last camera would block a smaller one
            guard let input = try? AVCaptureDeviceInput(device: dev), self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.running = false }
                return
            }
            self.session.addInput(input)
            var locked = false
            if raw, let f = dev.rawFormat {
                // Retry for cameras whose MJPEG frames all arrive damaged: their raw (YUY2) frames do not.
                locked = dev.lockFormat(f)
            } else {
                self.session.sessionPreset = self.session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
            }
            let out = AVCaptureVideoDataOutput()
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: self.capQ)
            if self.session.canAddOutput(out) { self.session.addOutput(out) }
            self.session.commitConfiguration()
            self.times = []; self.gaps = []; self.lastPTS = -1; self.lastAnalysis = -1
            self.frames = 0; self.drops = 0
            var b = CamMetrics()
            b.name = dev.localizedName
            b.model = dev.modelID == dev.localizedName ? dev.manufacturer : "\(dev.manufacturer) · \(dev.modelID)"
            b.kind = CamList.kind(dev)
            b.pixelFormat = CamList.fourCC(CMFormatDescriptionGetMediaSubType(dev.activeFormat.formatDescription))
            self.base = b
            self.session.startRunning()
            if locked { dev.unlockForConfiguration() }
            // The camera's native format is only final once it runs.
            self.base.pixelFormat = CamList.fourCC(CMFormatDescriptionGetMediaSubType(dev.activeFormat.formatDescription))
            let ok = self.session.isRunning
            DispatchQueue.main.async {
                self.running = ok; self.deviceID = dev.uniqueID; self.metrics = nil; self.stalled = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    guard self.running && self.deviceID == dev.uniqueID && self.metrics == nil else { return }
                    if raw || dev.rawFormat == nil { self.stalled = true } else { Self.needsRaw.insert(dev.uniqueID); self.start(dev, raw: true) }
                }
            }
        }
    }

    func stop() {
        capQ.async {
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async { self.running = false; self.deviceID = "" }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        frames += 1
        if lastPTS > 0 {
            let gap = t - lastPTS
            // A drop is a gap far longer than the usual one (so slow exposure in dim light is not a drop).
            let usual = gaps.count >= 10 ? gaps.sorted()[gaps.count / 2] : gap
            if gaps.count >= 10 && gap > usual * 1.8 { drops += max(1, Int((gap / usual).rounded()) - 1) }
            gaps.append(gap); if gaps.count > 30 { gaps.removeFirst() }
        }
        lastPTS = t
        times.append(t); while let f = times.first, t - f > 2 { times.removeFirst() }
        if lastAnalysis < 0 { lastAnalysis = t }
        guard t - lastAnalysis >= 1, !busy, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        lastAnalysis = t; busy = true
        let fps = times.count > 1 ? Double(times.count - 1) / (times.last! - times.first!) : 0
        var m = base
        m.fps = fps; m.drops = drops; m.dropRate = Double(drops) / Double(max(1, frames + drops))
        anQ.async {
            self.analyse(pb, into: &m)
            m.rescore()
            self.capQ.async { self.busy = false }
            DispatchQueue.main.async { self.metrics = m; self.onSample?(m) }
        }
    }

    /// One frame: colours, light, hue, noise and encoded sizes. Runs off the capture queue.
    private func analyse(_ pb: CVPixelBuffer, into m: inout CamMetrics) {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        m.width = w; m.height = h
        let bpp: Double = ["420v": 12, "420f": 12, "yuvs": 16, "2vuy": 16, "yuv2": 16, "BGRA": 32][m.pixelFormat] ?? 16
        m.rawMbps = Double(w * h) * bpp * m.fps / 1_000_000

        // Encoded sizes, in memory only.
        let img = CIImage(cvPixelBuffer: pb)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let jpg = ci.jpegRepresentation(of: img, colorSpace: srgb,
                                        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.9])
        let png = ci.pngRepresentation(of: img, format: .RGBA8, colorSpace: srgb)
        m.jpegKB = Double(jpg?.count ?? 0) / 1024; m.pngKB = Double(png?.count ?? 0) / 1024
        m.jpegMbps = Double(jpg?.count ?? 0) * 8 * m.fps / 1_000_000

        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let baseAddr = CVPixelBufferGetBaseAddress(pb) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let p = baseAddr.assumingMemoryBound(to: UInt8.self)

        // Unique colours and average RGB over every pixel.
        var sr: UInt64 = 0, sg: UInt64 = 0, sbl: UInt64 = 0
        var colours = 0
        bits.withUnsafeMutableBufferPointer { bp in
            bp.update(repeating: 0)
            for y in 0..<h {
                let row = p + y * bpr
                for x in 0..<w {
                    let o = x * 4
                    let b = UInt32(row[o]), g = UInt32(row[o + 1]), r = UInt32(row[o + 2])
                    sr &+= UInt64(r); sg &+= UInt64(g); sbl &+= UInt64(b)
                    let k = Int(r << 16 | g << 8 | b)
                    bp[k >> 6] |= 1 << UInt64(k & 63)
                }
            }
            for v in bp { colours += v.nonzeroBitCount }
        }
        let n = Double(w * h)
        m.uniqueColors = colours
        m.avgR = Double(sr) / n; m.avgG = Double(sg) / n; m.avgB = Double(sbl) / n

        // Lightness (HSL), luminosity (Rec. 709 weights), brightness (HSV value), saturation and hue, every 2nd pixel.
        var L = 0.0, Y = 0.0, V = 0.0, S = 0.0, hx = 0.0, hy = 0.0, cnt = 0.0
        for y in stride(from: 0, to: h, by: 2) {
            let row = p + y * bpr
            for x in stride(from: 0, to: w, by: 2) {
                let o = x * 4
                let b = Double(row[o]) / 255, g = Double(row[o + 1]) / 255, r = Double(row[o + 2]) / 255
                let mx = max(r, g, b), mn = min(r, g, b), c = mx - mn
                L += (mx + mn) / 2; V += mx; Y += 0.2126 * r + 0.7152 * g + 0.0722 * b
                if mx > 0 { S += c / mx }
                if c > 0 {
                    var hh: Double
                    if mx == r { hh = (g - b) / c } else if mx == g { hh = (b - r) / c + 2 } else { hh = (r - g) / c + 4 }
                    hh *= 60
                    hx += c * cos(hh * .pi / 180); hy += c * sin(hh * .pi / 180)   // weighted by colourfulness
                }
                cnt += 1
            }
        }
        m.lightness = 100 * L / cnt; m.luminosity = 100 * Y / cnt; m.brightness = 100 * V / cnt
        m.saturation = 100 * S / cnt
        m.hue = (atan2(hy, hx) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)

        // Noise: Immerkaer's fast estimate on the grey picture, with Accelerate (vImage + vDSP).
        m.noise = Self.noise(baseAddr, w: w, h: h, bpr: bpr)
    }

    static func noise(_ src: UnsafeMutableRawPointer, w: Int, h: Int, bpr: Int) -> Double {
        guard w > 2, h > 2 else { return 0 }
        var bgra = vImage_Buffer(data: src, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: bpr)
        var grey8 = vImage_Buffer(), greyF = vImage_Buffer(), lap = vImage_Buffer()
        defer { free(grey8.data); free(greyF.data); free(lap.data) }
        guard vImageBuffer_Init(&grey8, vImagePixelCount(h), vImagePixelCount(w), 8, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
              vImageBuffer_Init(&greyF, vImagePixelCount(h), vImagePixelCount(w), 32, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
              vImageBuffer_Init(&lap, vImagePixelCount(h), vImagePixelCount(w), 32, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        else { return 0 }
        // Memory order is B, G, R, A: Rec. 601 luma weights x 256.
        let mtx: [Int16] = [29, 150, 77, 0]
        vImageMatrixMultiply_ARGB8888ToPlanar8(&bgra, &grey8, mtx, 256, nil, 0, vImage_Flags(kvImageNoFlags))
        vImageConvert_Planar8toPlanarF(&grey8, &greyF, 255, 0, vImage_Flags(kvImageNoFlags))
        let k: [Float] = [1, -2, 1, -2, 4, -2, 1, -2, 1]
        vImageConvolve_PlanarF(&greyF, &lap, nil, 0, 0, k, 3, 3, 0, vImage_Flags(kvImageEdgeExtend))
        var sum: Float = 0
        for y in 1..<(h - 1) {
            let row = lap.data.advanced(by: y * lap.rowBytes).assumingMemoryBound(to: Float.self) + 1
            var s: Float = 0
            vDSP_svemg(row, 1, &s, vDSP_Length(w - 2))
            sum += s
        }
        return Double(sum) * sqrt(Double.pi / 2) / (6 * Double(w - 2) * Double(h - 2))
    }
}

/// Tests each camera for a few seconds, one after another, and keeps the averages.
final class CompareRunner: ObservableObject {
    @Published var results: [CamMetrics] = []
    @Published var status = ""
    @Published var busy = false
    let tester = CameraTester()

    func run(_ devs: [AVCaptureDevice], seconds: Double = 5, done: (([CamMetrics]) -> Void)? = nil) {
        guard !busy else { return }
        busy = true; results = []
        step(devs[...], seconds: seconds, done: done)
    }

    private func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    private func step(_ left: ArraySlice<AVCaptureDevice>, seconds: Double, done: (([CamMetrics]) -> Void)?) {
        guard let dev = left.first else {
            tester.stop(); tester.onSample = nil; busy = false
            status = "Done: \(results.count) camera\(results.count == 1 ? "" : "s") tested for \(Int(seconds)) s each"
            done?(results)
            return
        }
        status = "Testing \(dev.localizedName)…"
        var samples: [CamMetrics] = []
        tester.onSample = { samples.append($0) }
        tester.start(dev)
        let c0 = cpuSeconds(), t0 = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            // The first second is warm-up (exposure settling) when there are later samples.
            var m = CamMetrics.mean(samples.count > 1 ? Array(samples.dropFirst()) : samples)
            if samples.isEmpty { m = CamMetrics(); m.name = dev.localizedName; m.kind = CamList.kind(dev); m.model = "no usable frames" }
            m.cpuPct = 100 * (self.cpuSeconds() - c0) / Date().timeIntervalSince(t0)
            self.results.append(m)
            self.step(left.dropFirst(), seconds: seconds, done: done)
        }
    }
}

// MARK: UI (CAMERA tab)

struct SourcePanel: View {
    @ObservedObject var m: StudioModel
    @StateObject private var tester = CameraTester()
    @StateObject private var compare = CompareRunner()
    @State private var cams: [AVCaptureDevice] = []
    /// Which part to show: "SOURCE", "TEST", "COMPARE", or "ALL".
    var section: String = "ALL"

    private func refresh() { cams = CamList.physical() }
    private func shows(_ s: String) -> Bool { section == "ALL" || section == s }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k.uppercased()).font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Theme.secondary)
            Spacer()
            Text(v).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.neon).lineLimit(1)
        }
    }

    var body: some View {
        let pick = CamList.resolve(m.fx.source, in: cams)
        Group {
        if shows("SOURCE") {
        SectionHeader(title: "Cameras", trailing: "\(cams.count) found")
        ForEach(cams, id: \.uniqueID) { d in
            let on = pick.device?.uniqueID == d.uniqueID
            let usb = CamList.usbID(d)
            let ctl = m.cameras.first { $0.id == usb }
            let drives = ctl.map { c in c.supported && (m.hwDevice == c.index || (m.hwDevice.isEmpty && c.index == m.cameras.first { $0.supported }?.index)) } ?? false
            Button { m.pickSource(CamList.sourceID(d)) } label: {
                Card(active: on) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(d.localizedName).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                            Spacer()
                            Text(on ? "FEEDS KIYO PRO" : "USE FOR KIYO PRO")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(on ? Theme.neon : Theme.secondary)
                        }
                        HStack {
                            Text(CamList.kind(d) + (usb.map { " · " + $0 } ?? ""))
                                .font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.secondary)
                            Spacer()
                            if let c = ctl, c.supported {
                                Button(drives ? "CONTROLS: THIS ONE" : "CONTROL THIS ONE") { m.driveHardware(c.index) }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(drives ? Theme.neon : Theme.secondary)
                                    .help("The CAMERA and EFFECTS sliders, presets and re-apply drive this camera")
                            }
                        }
                        if drives {
                            infoRow("Model", m.hwCamera)
                            infoRow("Firmware", m.firmware)
                            infoRow("USB", m.usb.isEmpty ? "n/a" : m.usb)
                            infoRow("Driver", m.extStatus.replacingOccurrences(of: "Kiyo Pro camera: ", with: ""))
                        }
                        Text(ctl?.note ?? "Feed only: Kiyo Pro films with it and adds its effects.")
                            .font(.system(size: 10)).foregroundStyle(ctl?.supported == true ? Theme.neon : Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Film with \(d.localizedName) in Kiyo Pro, with all its effects")
        }
        let driven = m.cameras.first { $0.supported && (m.hwDevice.isEmpty ? true : $0.index == m.hwDevice) }
        if driven?.id == "1532:0e05" { KiyoProLensCard() }
        Card {
            VStack(alignment: .leading, spacing: 6) {
                if cams.isEmpty { Text("No camera found. Plug one in.").font(.system(size: 10)).foregroundStyle(Theme.secondary) }
                if pick.fellBack && !m.fx.source.isEmpty {
                    Text("The picked camera is unplugged. Kiyo Pro films with \(pick.device?.localizedName ?? "the Razer Kiyo") until it is back.")
                        .font(.system(size: 10)).foregroundStyle(.yellow).fixedSize(horizontal: false, vertical: true)
                }
                Text("Kiyo Pro is a virtual camera with the effects built in: pick it in Zoom, Teams, FaceTime, OBS or a browser. Kiyo Pro itself is never listed, so it cannot film itself. Your pick is saved in the profile. Firmware is read only here; it is never flashed from this app.")
                    .font(.system(size: 9)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        }
        if shows("TEST") {
        SectionHeader(title: "Test", trailing: tester.running ? "live" : nil)
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let d = pick.device {
                        Button(tester.running ? "STOP TEST" : "TEST \(d.localizedName.uppercased())") {
                            tester.running ? tester.stop() : tester.start(d)
                        }.buttonStyle(OutlineButtonStyle(color: tester.running ? Theme.danger : Theme.neon))
                        .disabled(compare.busy)
                    }
                    Spacer()
                }
                if let x = tester.metrics { MetricsTable(x: x) }
                else if tester.stalled {
                    Text("No usable frames from this camera. It may send damaged frames over USB: plug it straight into the Mac, or try another cable or port.")
                        .font(.system(size: 10)).foregroundStyle(.yellow).fixedSize(horizontal: false, vertical: true)
                }
                else if tester.running { Text("Measuring…").font(.system(size: 10)).foregroundStyle(Theme.secondary) }
                Text("Measured in memory once a second. Frames are never saved.")
                    .font(.system(size: 9)).foregroundStyle(Theme.secondary)
            }
        }
        }
        if shows("COMPARE") {
        SectionHeader(title: "Compare", trailing: compare.busy ? "running" : nil)
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("COMPARE ALL · 5 S EACH") { tester.stop(); compare.run(cams) }
                        .buttonStyle(OutlineButtonStyle()).disabled(compare.busy || cams.isEmpty)
                    Spacer()
                }
                if !compare.status.isEmpty { Text(compare.status).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.neon) }
                if !compare.results.isEmpty { CompareTable(rows: compare.results) }
            }
        }
        }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in refresh() }
        .onDisappear { tester.stop() }
    }
}

/// The rows a test shows, shared by the live panel and the side-by-side view.
enum MetricRows {
    static let all: [(String, (CamMetrics) -> String)] = [
        ("Model", { $0.model.isEmpty ? $0.kind : $0.model }),
        ("FPS", { String(format: "%.1f", $0.fps) }),
        ("Frame drops", { "\($0.drops) (\(String(format: "%.1f", $0.dropRate * 100))%)" }),
        ("Resolution", { "\($0.width)×\($0.height)" }),
        ("Megapixels", { String(format: "%.2f MP", $0.megapixels) }),
        ("Aspect ratio", { $0.aspect }),
        ("Pixel format", { $0.pixelFormat }),
        ("Bitrate raw", { String(format: "%.0f Mbit/s", $0.rawMbps) }),
        ("Bitrate JPEG", { String(format: "%.1f Mbit/s", $0.jpegMbps) }),
        ("PNG frame", { String(format: "%.0f KB", $0.pngKB) }),
        ("JPEG frame", { String(format: "%.0f KB", $0.jpegKB) }),
        ("Unique colours", { "\($0.uniqueColors)" }),
        ("Average RGB", { String(format: "%.0f, %.0f, %.0f", $0.avgR, $0.avgG, $0.avgB) }),
        ("Lightness", { String(format: "%.1f%%", $0.lightness) }),
        ("Luminosity", { String(format: "%.1f%%", $0.luminosity) }),
        ("Brightness", { String(format: "%.1f%%", $0.brightness) }),
        ("Hue", { String(format: "%.0f°", $0.hue) }),
        ("Saturation", { String(format: "%.1f%%", $0.saturation) }),
        ("Noise σ", { String(format: "%.2f", $0.noise) }),
        ("Score", { String(format: "%.0f / 100", $0.score) }),
    ]
}

struct MetricsTable: View {
    let x: CamMetrics
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(x.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
            ForEach(MetricRows.all, id: \.0) { r in
                HStack {
                    Text(r.0).font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    Spacer()
                    Text(r.1(x)).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(r.0 == "Score" ? Theme.neon : Theme.text)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Text(CamMetrics.formula).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Lightness = (max+min)/2 · luminosity = 0.2126R+0.7152G+0.0722B · brightness = max(R,G,B) · noise = Immerkaer σ on grey")
                .font(.system(size: 9)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct CompareTable: View {
    let rows: [CamMetrics]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                GridRow {
                    Text("").font(.system(size: 10))
                    ForEach(rows.indices, id: \.self) { i in
                        Text(rows[i].name).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1)
                    }
                }
                ForEach(MetricRows.all, id: \.0) { r in
                    GridRow {
                        Text(r.0).font(.system(size: 10)).foregroundStyle(Theme.secondary)
                        ForEach(rows.indices, id: \.self) { i in
                            Text(r.1(rows[i])).font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(r.0 == "Score" ? Theme.neon : Theme.text).lineLimit(1)
                        }
                    }
                }
                GridRow {
                    Text("App CPU").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    ForEach(rows.indices, id: \.self) { i in
                        Text(String(format: "%.0f%%", rows[i].cpuPct)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.text)
                    }
                }
            }
        }
    }
}

// MARK: headless compare (`KiyoDriver --compare out.json [--kiyo-pro]`): numbers only, no frames.
// --kiyo-pro tests only the Kiyo Pro camera itself, as a client would see it (to measure the camera extension).

enum HeadlessCompare {
    static var runner: CompareRunner?
    static func run(to path: String, seconds: Double, kiyoPro: Bool = false) {
        let go = {
            DispatchQueue.main.async {
                let r = CompareRunner(); runner = r
                let devs = kiyoPro ? [AVCaptureDevice(uniqueID: kiyoDeviceUID)].compactMap { $0 } : CamList.physical()
                r.run(devs, seconds: seconds) { res in
                    let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try? e.encode(res).write(to: URL(fileURLWithPath: path))
                    NSApp.terminate(nil)
                }
            }
        }
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { go() }
        else { AVCaptureDevice.requestAccess(for: .video) { _ in go() } }
    }
}

/// Kiyo Pro (1532:0e05) lens settings that live in the Razer extension unit: field of view, HDR and autofocus
/// mode, plus save to the camera's settings memory. Runs `kiyoctl razer ...`, which works while other apps film.
/// The camera cannot report these back, so the card shows what was last sent, not a reading.
struct KiyoProLensCard: View {
    @AppStorage("kiyoPro.fov") private var fov = "wide"
    @AppStorage("kiyoPro.hdr") private var hdr = "off"
    @AppStorage("kiyoPro.hdrMode") private var hdrMode = "bright"
    @AppStorage("kiyoPro.af") private var af = "responsive"
    @State private var status = "Not measured on a Kiyo Pro yet: values are what was sent, the camera cannot report them."

    private func send(_ args: [String]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Kiyoctl.run(["razer"] + args)
            let text = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { status = r.code == 0 ? "Sent: " + text : "Refused: " + text }
        }
    }

    private func row(_ title: String, _ items: [(String, String)], _ sel: Binding<String>, _ setting: String) -> some View {
        HStack {
            Text(title).font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Theme.secondary)
            Spacer()
            Picker("", selection: Binding(get: { sel.wrappedValue }, set: { sel.wrappedValue = $0; send([setting, $0]) })) {
                ForEach(items, id: \.0) { Text($0.1).tag($0.0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 240)
        }
    }

    var body: some View {
        SectionHeader(title: "Kiyo Pro lens", trailing: "Razer unit")
        Card {
            VStack(alignment: .leading, spacing: 8) {
                row("FIELD OF VIEW", [("wide", "Wide 103°"), ("medium", "Medium 90°"), ("narrow", "Narrow 80°")], $fov, "fov")
                row("HDR", [("off", "Off"), ("on", "On")], $hdr, "hdr")
                row("HDR MODE", [("bright", "Bright"), ("dark", "Dark")], $hdrMode, "hdr-mode")
                row("AUTOFOCUS", [("responsive", "Responsive"), ("passive", "Passive")], $af, "af")
                HStack {
                    Button("SAVE TO CAMERA") { send(["save-to-camera", "--yes"]) }
                        .buttonStyle(OutlineButtonStyle())
                        .help("Keep these settings in the camera's settings memory across a replug. Never touches firmware.")
                    Spacer()
                }
                Text(status).font(.system(size: 9)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
