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
    var tapped: Bool { tap != nil }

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
        let s = AVCaptureSession()
        s.sessionPreset = .hd1280x720
        if s.canAddInput(input) { s.addInput(input) }
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: q)
        if s.canAddOutput(out) { s.addOutput(out) }
        session = s
        q.async { s.startRunning() }
        began("Camera: \(name)")
    }

    private func began(_ name: String) {
        error = ""; source = name; running = true; result = CheckResult(); fps = 0
        q.async { self.analyzer.reset(); self.frames = 0; self.analysed = 0; self.lastT = 0 }
        meter = ProcessCPU()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        stream?.stopCapture { _ in }; stream = nil
        if let s = session { q.async { s.stopRunning() } }; session = nil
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
        analyzer.process(pb, time: t)
        analysed += 1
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
        handle(pb, CMSampleBufferGetPresentationTimeStamp(sb).seconds)
    }
}

// MARK: in-app bench (numbers only; no frames leave memory)
/// KIYO_CHECK_BENCH="camera,seconds,on|off,character,/path/out.json" runs the analyzer on a camera inside the app
/// (which already has camera access), writes score, CPU % and fps as JSON, then quits.
enum CheckBench {
    static func runIfAsked(_ m: StudioModel) {
        guard let spec = ProcessInfo.processInfo.environment["KIYO_CHECK_BENCH"] else { return }
        let p = spec.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard p.count >= 5 else { return }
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
            guard c.running || waited >= 15 else { return }
            n += 1
            guard n > 7 else { return }                        // 7 s warm-up after the camera starts, not measured
            fpsT.append(c.fps); cpuT.append(c.cpu)
            if let s = c.result.score { trace.append(s) }
            guard Double(n - 7) >= secs else { return }
            t.invalidate(); c.stop()
            m.fx.character = saved
            func avg(_ a: [Double]) -> Double { a.isEmpty ? 0 : (a.reduce(0, +) / Double(a.count) * 10).rounded() / 10 }
            let tail = trace.suffix(max(1, trace.count / 2)).sorted()
            var o: [String: Any] = ["camera": cam, "analyze": on, "character": ch, "seconds": Int(secs),
                                    "cpu_pct_app": avg(cpuT), "fps": avg(fpsT),
                                    "source": c.source, "error": c.error, "tapped_preview": c.tapped]
            if on {
                o["score_final"] = c.result.score.map { ($0 * 10).rounded() / 10 } ?? NSNull()
                o["score_median_2nd_half"] = tail.isEmpty ? NSNull() : (tail[tail.count / 2] * 10).rounded() / 10
                o["faces"] = c.result.faces
                o["face_width_pct"] = (c.result.faceWidth * 1000).rounded() / 10
                o["signals"] = c.result.signals.map { "\($0.id)=\($0.ready ? String(format: "%.2f", $0.suspicion) : "n/a") | \($0.detail)" }
            }
            if let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: out))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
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
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(c.result.score.map { String(format: "%.0f", $0) } ?? "–")
                                .font(.system(size: 34, weight: .black, design: .monospaced)).foregroundStyle(color(c.result.score))
                            Text("/ 100").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                            Spacer()
                        }
                        Text(c.result.verdict).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text)
                        ForEach(c.result.signals) { s in
                            HStack(alignment: .top, spacing: 8) {
                                Circle().fill(s.ready ? color(s.suspicion * 100) : Theme.border).frame(width: 7, height: 7).padding(.top, 3)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.name).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.text)
                                    Text(s.ready ? s.detail : "collecting…").font(.system(size: 9)).foregroundStyle(Theme.secondary)
                                }
                                Spacer()
                                Text(s.ready ? String(format: "%.0f", s.suspicion * 100) : "–")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                }
            }
            if !c.error.isEmpty { Text(c.error).font(.system(size: 10)).foregroundStyle(Theme.danger) }
            SectionHeader(title: "Test on a camera")
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Run the same check on a camera to see what a real face scores. Try the Kiyo Pro with a STYLE character on to see a generated face.")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    ChipPicker(items: ["Razer Kiyo", "Kiyo Pro"], selection: $testCam)
                    Button("CHECK CAMERA") { c.startCamera(testCam) }.buttonStyle(OutlineButtonStyle())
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
