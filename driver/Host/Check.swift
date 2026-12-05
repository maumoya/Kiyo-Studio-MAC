// Kiyo Studio CHECK tab: pick a call window (Zoom, Meet, Teams, FaceTime, a browser) and read a live score for
// how likely the other person's video is generated or face-swapped. A heuristic, never proof.
// Frames stay in memory on this Mac: nothing is saved or uploaded. The analyzer is CheckSignals.swift.
import SwiftUI
import AppKit
import AVFoundation
import ScreenCaptureKit

/// Apps that carry video calls; the picker shows these first ("Show all windows" lists the rest).
let callApps: [String: String] = [
    "us.zoom.xos": "Zoom", "com.microsoft.teams2": "Teams", "com.microsoft.teams": "Teams",
    "com.apple.FaceTime": "FaceTime", "com.google.Chrome": "Chrome", "com.apple.Safari": "Safari",
    "company.thebrowser.Browser": "Arc", "org.mozilla.firefox": "Firefox", "com.microsoft.edgemac": "Edge",
    "com.brave.Browser": "Brave", "com.hnc.Discord": "Discord", "com.tinyspeck.slackmacgap": "Slack",
    "net.whatsapp.WhatsApp": "WhatsApp", "Cisco-Systems.Spark": "Webex", "com.cisco.webexmeetingsapp": "Webex",
]

final class CallCheck: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    struct Win: Identifiable, Hashable { let id: CGWindowID; let app: String; let title: String; let call: Bool }

    @Published var windows: [Win] = []
    @Published var showAll = false { didSet { refresh() } }
    @Published var selected: CGWindowID?
    @Published var running = false
    @Published var source = ""            // what is being checked, e.g. "Zoom: Meeting" or "Camera: Razer Kiyo"
    @Published var result = CheckResult()
    @Published var fps = 0.0
    @Published var cpu = 0.0
    @Published var needsPermission = false
    @Published var error = ""
    var analyze = true                    // false: capture only (bench "before" number)

    private let analyzer = CheckAnalyzer()
    private let q = DispatchQueue(label: "check.frames", qos: .userInitiated)
    private var stream: SCStream?
    private var session: AVCaptureSession?
    private var lastT = 0.0, frames = 0, analysed = 0
    /// Bench diagnostics (numbers only): frame size and format, mean brightness, frames with a face.
    private(set) var diag = (w: 0, h: 0, format: "", luma: 0.0, lumaN: 0, analysed: 0, withFace: 0)
    private var rawRetry: DispatchWorkItem?
    private var meter = ProcessCPU()
    private var timer: Timer?
    private var all: [SCWindow] = []

    // MARK: window list
    func refresh() {
        needsPermission = !CGPreflightScreenCaptureAccess()
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, err in
            let me = Bundle.main.bundleIdentifier
            let wins = (content?.windows ?? []).filter {
                $0.frame.width >= 240 && $0.frame.height >= 180 && $0.owningApplication?.bundleIdentifier != me
            }
            DispatchQueue.main.async {
                if content == nil { self.needsPermission = true; self.windows = []; return }
                self.all = wins
                self.windows = wins.compactMap { w in
                    let bid = w.owningApplication?.bundleIdentifier ?? ""
                    let call = callApps[bid] != nil
                    guard call || self.showAll else { return nil }
                    let app = callApps[bid] ?? w.owningApplication?.applicationName ?? "App"
                    return Win(id: w.windowID, app: app, title: (w.title ?? "").isEmpty ? "Window \(w.windowID)" : w.title!, call: call)
                }.sorted { ($0.call ? 0 : 1, $0.app) < ($1.call ? 0 : 1, $1.app) }
                if let s = self.selected, !self.windows.contains(where: { $0.id == s }) { self.selected = nil }
                if self.selected == nil { self.selected = self.windows.first?.id }
            }
        }
    }

    func askPermission() {
        CGRequestScreenCaptureAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    // MARK: start / stop
    func startWindow() {
        guard let id = selected, let w = all.first(where: { $0.windowID == id }) else { error = "Pick a window first"; return }
        stop()
        let cfg = SCStreamConfiguration()
        let scale = min(1, 1280 / max(w.frame.width, 1))           // analyse at most 1280 px wide
        cfg.width = Int(w.frame.width * scale); cfg.height = Int(w.frame.height * scale)
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 15)
        cfg.queueDepth = 3
        cfg.showsCursor = false
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg, delegate: self)
        do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: q) } catch { self.error = error.localizedDescription; return }
        stream = s
        let name = windows.first { $0.id == id }.map { "\($0.app): \($0.title)" } ?? "Window"
        s.startCapture { err in
            DispatchQueue.main.async {
                if let err { self.error = err.localizedDescription; self.needsPermission = !CGPreflightScreenCaptureAccess(); self.stream = nil; return }
                self.began(name)
            }
        }
    }

    /// Test source: run the same analyzer on a camera (a plain Razer Kiyo, or the Kiyo Pro with a character on).
    /// The app's own preview already holds the Kiyo Pro; a second session in this process would get no frames,
    /// so the check taps that session with an extra output instead.
    weak var shared: AVCaptureSession?
    private var tap: AVCaptureVideoDataOutput?
    private var pausedShared = false
    var tapped: Bool { tap != nil }
    var benchDiag: (w: Int, h: Int, format: String, luma: Double, lumaN: Int, analysed: Int, withFace: Int) { q.sync { diag } }

    func startCamera(_ name: String) {
        stop()
        if let ps = shared, ps.inputs.contains(where: { ($0 as? AVCaptureDeviceInput)?.device.localizedName == name }) {
            let out = AVCaptureVideoDataOutput()
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: q)
            ps.beginConfiguration(); if ps.canAddOutput(out) { ps.addOutput(out) }; ps.commitConfiguration()
            tap = out
            began("Camera: \(name)")
            return
        }
        let devs = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices
        guard let dev = devs.first(where: { $0.localizedName == name }), let input = try? AVCaptureDeviceInput(device: dev) else {
            error = "No camera named \(name)"; return
        }
        // Only one running session per process gets frames: pause the Kiyo Pro preview while another camera is tested.
        if let ps = shared, ps.isRunning { pausedShared = true; ps.stopRunning() }
        began("Camera: \(name)")
        open(dev, input, raw: CameraTester.needsRaw.contains(dev.uniqueID))
        // Some USB2 webcams (the ASUS) send only damaged MJPEG at 720p, which macOS drops: retry raw (YUY2) once.
        let retry = DispatchWorkItem { [weak self] in
            guard let self, self.running, self.session != nil, dev.rawFormat != nil,
                  !CameraTester.needsRaw.contains(dev.uniqueID), self.q.sync(execute: { self.diag.w == 0 }) else { return }
            CameraTester.needsRaw.insert(dev.uniqueID)
            if let old = self.session { self.q.async { old.stopRunning() } }
            guard let again = try? AVCaptureDeviceInput(device: dev) else { return }
            self.open(dev, again, raw: true)
        }
        rawRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: retry)
    }

    private func open(_ dev: AVCaptureDevice, _ input: AVCaptureDeviceInput, raw: Bool) {
        let s = AVCaptureSession()
        s.sessionPreset = s.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        if s.canAddInput(input) { s.addInput(input) }
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: q)
        if s.canAddOutput(out) { s.addOutput(out) }
        session = s
        let f = raw ? dev.rawFormat : nil
        q.async {
            // The format only holds if the device stays locked until startRunning (see lockFormat).
            let locked = f.map { dev.lockFormat($0) } ?? false
            s.startRunning()
            if locked { dev.unlockForConfiguration() }
            self.diag.format = CamList.fourCC(CMFormatDescriptionGetMediaSubType(dev.activeFormat.formatDescription))
        }
    }

    private func began(_ name: String) {
        error = ""; source = name; running = true; result = CheckResult(); fps = 0
        q.async { self.analyzer.reset(); self.frames = 0; self.analysed = 0; self.lastT = 0; self.diag = (0, 0, "", 0, 0, 0, 0) }
        meter = ProcessCPU()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        rawRetry?.cancel(); rawRetry = nil
        stream?.stopCapture { _ in }; stream = nil
        if let s = session { q.async { s.stopRunning() } }; session = nil
        if pausedShared, let ps = shared { pausedShared = false; q.async { ps.startRunning() } }
        if let t = tap, let ps = shared { ps.beginConfiguration(); ps.removeOutput(t); ps.commitConfiguration() }; tap = nil
        running = false
    }

    private func tick() {
        let on = analyze
        let (n, r) = q.sync { () -> (Int, CheckResult) in
            let n = on ? self.analysed : self.frames
            self.analysed = 0; self.frames = 0
            return (n, self.analyzer.result)
        }
        fps = Double(n); cpu = meter.percent()
        if on { result = r }
    }

    // MARK: frames (on q)
    private func handle(_ pb: CVPixelBuffer, _ t: Double) {
        frames += 1
        guard analyze, t - lastT >= 1 / 15.5 else { return }    // 15 fps is enough for pulse and blinks
        lastT = t
        let r = analyzer.process(pb, time: t)
        analysed += 1
        diag.analysed += 1
        if r.faces > 0 { diag.withFace += 1 }
        if diag.analysed % 15 == 1 { sampleLuma(pb) }
    }

    /// Mean brightness 0…255 of a sparse grid of BGRA pixels: tells a dark or covered lens from an empty room.
    private func sampleLuma(_ pb: CVPixelBuffer) {
        diag.w = CVPixelBufferGetWidth(pb); diag.h = CVPixelBufferGetHeight(pb)
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return }
        let row = CVPixelBufferGetBytesPerRow(pb)
        var sum = 0.0, n = 0
        for y in stride(from: 0, to: diag.h, by: 16) {
            for x in stride(from: 0, to: diag.w, by: 16) {
                let p = base + y * row + x * 4
                sum += 0.114 * Double(p[0]) + 0.587 * Double(p[1]) + 0.299 * Double(p[2]); n += 1
            }
        }
        if n > 0 { diag.luma = (diag.luma * Double(diag.lumaN) + sum / Double(n)) / Double(diag.lumaN + 1); diag.lumaN += 1 }
    }

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid, let pb = CMSampleBufferGetImageBuffer(sb),
              let att = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = att[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        handle(pb, CMSampleBufferGetPresentationTimeStamp(sb).seconds)
    }

    func stream(_ s: SCStream, didStopWithError e: Error) {
        DispatchQueue.main.async { self.error = "Capture stopped: \(e.localizedDescription)"; self.stop() }
    }

    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        if diag.w == 0 { diag.w = CVPixelBufferGetWidth(pb); diag.h = CVPixelBufferGetHeight(pb) }
        handle(pb, CMSampleBufferGetPresentationTimeStamp(sb).seconds)
    }
}

// MARK: in-app bench (numbers only; no frames leave memory)
/// KIYO_CHECK_BENCH="camera,seconds,on|off,character,/path/out.json" runs the analyzer on a camera inside the app
/// (which already has camera access), writes score, CPU % and fps as JSON, then quits.
enum CheckBench {
    @discardableResult static func runIfAsked(_ m: StudioModel) -> Bool {
        guard let spec = ProcessInfo.processInfo.environment["KIYO_CHECK_BENCH"] else { return false }
        let p = spec.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard p.count >= 5 else { return false }
        let cam = p[0], secs = Double(p[1]) ?? 40, on = p[2] != "off", ch = p[3], out = p[4]
        let saved = m.fx.character
        if ch != "none" { m.fx.character = ch }
        let c = m.check
        c.analyze = on
        // The Kiyo Pro is the app's own virtual camera: wait (up to 15 s) for the preview to run, then tap it.
        var waited = 0
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            waited += 1
            if cam == "Kiyo Pro" && !m.preview.running && waited < 15 { return }
            t.invalidate(); c.startCamera(cam)
        }
        var trace: [Double] = [], fpsT: [Double] = [], cpuT: [Double] = []
        var n = 0
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            let failed = !c.error.isEmpty                      // e.g. no such camera: write the error now, don't hang
            guard c.running || waited >= 15 || failed else { return }
            n += 1
            guard failed || n > 7 else { return }              // 7 s warm-up after the camera starts, not measured
            fpsT.append(c.fps); cpuT.append(c.cpu)
            if let s = c.result.score { trace.append(s) }
            guard failed || Double(n - 7) >= secs else { return }
            if !failed && fpsT.allSatisfy({ $0 == 0 }) {
                c.error = "No frames from \(cam): is it plugged in and not held by another app?"
            }
            t.invalidate(); c.stop()
            m.fx.character = saved
            func avg(_ a: [Double]) -> Double { a.isEmpty ? 0 : (a.reduce(0, +) / Double(a.count) * 10).rounded() / 10 }
            let tail = trace.suffix(max(1, trace.count / 2)).sorted()
            var o: [String: Any] = ["camera": cam, "analyze": on, "character": ch, "seconds": Int(secs),
                                    "cpu_pct_app": avg(cpuT), "fps": avg(fpsT),
                                    "source": c.source, "error": c.error, "tapped_preview": c.tapped,
                                    "frame": "\(c.benchDiag.w)x\(c.benchDiag.h)", "device_format": c.benchDiag.format]
            if on {
                o["score_final"] = c.result.score.map { ($0 * 10).rounded() / 10 } ?? NSNull()
                o["score_median_2nd_half"] = tail.isEmpty ? NSNull() : (tail[tail.count / 2] * 10).rounded() / 10
                o["faces"] = c.result.faces
                let d = c.benchDiag
                o["frames_analysed"] = d.analysed
                o["frames_with_face"] = d.withFace
                o["mean_luma"] = (d.luma * 10).rounded() / 10
                o["face_width_pct"] = (c.result.faceWidth * 1000).rounded() / 10
                o["signals"] = c.result.signals.map { "\($0.id)=\($0.ready ? String(format: "%.2f", $0.suspicion) : "n/a") | \($0.detail)" }
            }
            if let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: out))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
        return true
    }
}

// MARK: UI
struct CheckTab: View {
    @ObservedObject var m: StudioModel
    @ObservedObject var c: CallCheck
    @State private var testCam = "Razer Kiyo"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "Call check", trailing: "heuristic")
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Reads the other person's video in a call window and scores signs of a generated or swapped face: pulse in the skin, blinking, landmark jitter, blend seams at the face edge, noise mismatch and lighting.")
                        .font(.system(size: 10)).foregroundStyle(Theme.text)
                    Text("A heuristic, never proof. Call apps compress and filter video, so a real person can score high and a good fake can score low. Ask a question only they can answer before you trust or act.")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.yellow)
                    Text("Frames stay on this Mac in memory. Nothing is saved or uploaded.")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }
            }
            if c.needsPermission {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Kiyo Studio needs Screen Recording permission to read a call window. Turn it on for KiyoDriver, then press Refresh.")
                            .font(.system(size: 10)).foregroundStyle(Theme.text)
                        Button("OPEN SCREEN RECORDING SETTINGS") { c.askPermission() }.buttonStyle(OutlineButtonStyle())
                    }
                }
            }
            SectionHeader(title: "Call window", trailing: "\(c.windows.count) found")
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    if c.windows.isEmpty {
                        Text(c.showAll ? "No windows found." : "No call window found. Open Zoom, Meet, Teams or FaceTime, or show all windows.")
                            .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    } else {
                        Picker("", selection: $c.selected) {
                            ForEach(c.windows) { w in Text("\(w.app): \(w.title)").lineLimit(1).tag(Optional(w.id)) }
                        }.labelsHidden()
                    }
                    ToggleRow(title: "Show all windows", isOn: $c.showAll)
                    HStack {
                        Button("REFRESH") { c.refresh() }.buttonStyle(OutlineButtonStyle())
                        Spacer()
                        if c.running { Button("STOP") { c.stop() }.buttonStyle(OutlineButtonStyle()) }
                        else { Button("CHECK WINDOW") { c.startWindow() }.buttonStyle(OutlineButtonStyle()).disabled(c.selected == nil) }
                    }
                }
            }
            if c.running || c.result.score != nil {
                SectionHeader(title: "Score", trailing: String(format: "%.0f fps · CPU %.0f%%", c.fps, c.cpu))
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(c.source).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.secondary).lineLimit(1)
                        RealGauge(score: c.result.score)
                        Text(c.result.verdict).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text)
                        SignalBars(signals: c.result.signals)
                        Text("Bars point to what each sign says; longer bars count more. They add up to the needle. Not a probability.")
                            .font(.system(size: 8)).foregroundStyle(Theme.secondary)
                    }
                }
            }
            if !c.error.isEmpty { Text(c.error).font(.system(size: 10)).foregroundStyle(Theme.danger) }
            SectionHeader(title: "Select a camera")
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Run the same check on a camera to see what a real face scores. Try the Kiyo Pro with a STYLE character on to see a generated face.")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    ChipPicker(items: ["Razer Kiyo", "Kiyo Pro"], selection: $testCam)
                    Button("RUN ANALYSIS") { c.startCamera(testCam) }.buttonStyle(OutlineButtonStyle())
                }
            }
        }
        .onAppear { c.refresh() }
    }

    private func color(_ s: Double?) -> Color {
        guard let s else { return Theme.secondary }
        return s < 30 ? Theme.neon : s < 60 ? .yellow : Theme.danger
    }
}

/// The needle: where the whole check lands between AI / edited (left) and real (right). Not a probability.
struct RealGauge: View {
    let score: Double?          // suspicion 0…100; the needle shows 100 − score toward REAL
    var body: some View {
        let real = score.map { 100 - $0 }
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(real.map { String(format: "%.0f", $0) } ?? "–")
                    .font(.system(size: 30, weight: .black, design: .monospaced)).foregroundStyle(tint(real))
                Text("/ 100 toward REAL").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                Spacer()
            }
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    LinearGradient(colors: [Theme.danger, .yellow.opacity(0.8), Theme.neon], startPoint: .leading, endPoint: .trailing)
                        .frame(height: 8).clipShape(Capsule()).opacity(0.85)
                    ForEach([0.3, 0.7], id: \.self) { t in
                        Rectangle().fill(Theme.canvas).frame(width: 2, height: 8).offset(x: w * t - 1)
                    }
                    if let r = real {
                        Rectangle().fill(Theme.text).frame(width: 3, height: 18)
                            .shadow(color: tint(r), radius: 4)
                            .offset(x: max(0, min(w - 3, w * r / 100 - 1.5)))
                            .animation(.easeOut(duration: 0.4), value: r)
                    }
                }.frame(height: 18)
            }.frame(height: 18)
            HStack {
                Text("◀ AI / EDITED").foregroundStyle(Theme.danger)
                Spacer()
                Text("UNCLEAR").foregroundStyle(Theme.secondary)
                Spacer()
                Text("REAL ▶").foregroundStyle(Theme.neon)
            }.font(.system(size: 8, weight: .bold, design: .monospaced))
        }
    }
    private func tint(_ r: Double?) -> Color {
        guard let r else { return Theme.secondary }
        return r > 70 ? Theme.neon : r > 40 ? .yellow : Theme.danger
    }
}

/// One diverging bar per sign: left (red) = looks edited or generated, right (green) = looks real.
/// Length = how strongly the sign leans × how much it counts in the score.
struct SignalBars: View {
    let signals: [CheckSignal]
    var body: some View {
        let maxW = signals.map(\.weight).max() ?? 1
        VStack(alignment: .leading, spacing: 7) {
            ForEach(signals) { s in
                let lean = s.ready ? (0.5 - s.suspicion) * 2 * (s.weight / max(maxW, 1e-6)) : 0   // −1 AI … +1 real
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(s.name).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.text)
                            .frame(width: 104, alignment: .leading).lineLimit(1)
                        GeometryReader { g in
                            let half = g.size.width / 2
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Theme.raised).frame(height: 10)
                                if s.ready {
                                    Rectangle().fill(lean < 0 ? Theme.danger : Theme.neon)
                                        .frame(width: max(2, abs(lean) * half), height: 10)
                                        .offset(x: lean < 0 ? half - abs(lean) * half : half)
                                        .animation(.easeOut(duration: 0.4), value: lean)
                                } else {
                                    Text("collecting…").font(.system(size: 8, design: .monospaced)).foregroundStyle(Theme.secondary)
                                        .frame(width: g.size.width)
                                }
                                Rectangle().fill(Theme.secondary.opacity(0.7)).frame(width: 1, height: 14).offset(x: half - 0.5)
                            }
                        }.frame(height: 14)
                        Text(s.ready ? String(format: "%+.0f", lean * 100) : "–")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(!s.ready ? Theme.secondary : lean < 0 ? Theme.danger : Theme.neon)
                            .frame(width: 30, alignment: .trailing)
                    }
                    if s.ready {
                        Text(s.detail).font(.system(size: 8)).foregroundStyle(Theme.secondary).lineLimit(2)
                            .padding(.leading, 110)
                    }
                }
            }
        }
    }
}
