// STEALTH / Guard mode: turn the Mac into a local-only security camera.
// Armed, it snaps whoever is at the keyboard — on wake, on unlock and every N seconds —
// and saves timestamped JPEGs on this Mac only (no cloud, owner-only, like Prey's "missing" photos).
// A keep-awake assertion lets the DISPLAY sleep (dark) while the system keeps running, so capture
// continues after the screen goes black.
//
// Honest limit: on the Razer Kiyo (and every reputable USB webcam and Apple internal camera) the
// capture indicator light is wired to the sensor in hardware/firmware — there is no host command to
// turn it off (see iSeeYou, Checkoway & Davidson, 2014; the only known bypass was a firmware exploit
// Apple has since closed). So Guard mode cannot hide that the camera is on; it is a local evidence
// recorder and deterrent, not covert spyware.
import SwiftUI
import AppKit
import AVFoundation
import CoreImage
import IOKit.pwr_mgt

final class StealthGuard: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let shared = StealthGuard()

    @Published var armed = false
    @Published var shots = 0
    @Published var lastShot: NSImage?
    @Published var lastAt = ""
    @Published var status = "Disarmed."
    @Published var denied = false

    // Options
    @Published var motion = true           // capture when the scene moves (the main trigger)
    @Published var sensitivity = 0.5       // 0 = only big moves … 1 = twitchy
    @Published var intervalSec = 0.0       // extra periodic snapshot while armed (0 = motion/triggers only)
    @Published var onWakeUnlock = true     // snap on wake and on unlock
    @Published var keepAwake = true        // keep the system awake (display may sleep) so it keeps watching
    @Published var moved = 0               // motion-triggered captures this session

    let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("KiyoStudio/Stealth", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    private let session = AVCaptureSession()
    private let q = DispatchQueue(label: "kiyo.stealth.capture")
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var want = false
    private var byMotion = false           // the pending capture was triggered by motion
    private var lastGrid: [Float]?         // coarse luma grid of the previous analysed frame
    private var lastMotionCheck = Date.distantPast
    private var lastMotionShot = Date.distantPast
    private var timer: Timer?
    private var assertion: IOPMAssertionID = 0
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    var count: Int { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".jpg") }.count) ?? 0 }

    func toggle() { armed ? disarm() : arm() }

    func arm() {
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { reallyArm() }
        else { AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { if ok { self.reallyArm() } else { self.denied = true; self.status = "Camera access is off. Turn it on in System Settings > Privacy." } } }
        }
    }

    private func reallyArm() {
        let cams = CamList.physical()
        guard let dev = cams.first(where: CamList.isKiyo) ?? cams.first else { status = "No camera found. Plug one in."; return }
        q.async {
            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }
            self.session.outputs.forEach { self.session.removeOutput($0) }
            self.session.sessionPreset = self.session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
            guard let input = try? AVCaptureDeviceInput(device: dev), self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.status = "Could not open \(dev.localizedName)." }
                return
            }
            self.session.addInput(input)
            let out = AVCaptureVideoDataOutput()
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: self.q)
            if self.session.canAddOutput(out) { self.session.addOutput(out) }
            self.session.commitConfiguration()
            self.lastGrid = nil            // start motion detection fresh
            self.session.startRunning()
            let ok = self.session.isRunning
            DispatchQueue.main.async {
                guard ok else { self.status = "Camera did not start."; return }
                self.armed = true
                self.want = true                       // one shot right away, to prove it is watching
                self.status = "Armed — watching with \(dev.localizedName)."
                self.startTimer()
                self.holdAwake(self.keepAwake)
                self.watchLockWake(self.onWakeUnlock)
            }
        }
    }

    func disarm() {
        q.async {
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async {
                self.armed = false
                self.status = "Disarmed. \(self.count) shot\(self.count == 1 ? "" : "s") saved."
                self.timer?.invalidate(); self.timer = nil
                self.holdAwake(false)
                self.unwatch()
            }
        }
    }

    private func startTimer() {
        timer?.invalidate(); timer = nil
        guard intervalSec >= 1 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: intervalSec, repeats: true) { [weak self] _ in self?.want = true }
    }

    /// Prevent *system* idle sleep (not display sleep): the screen can go dark while the camera keeps capturing.
    private func holdAwake(_ on: Bool) {
        if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        guard on else { return }
        IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Kiyo Studio Guard is watching" as CFString, &assertion)
    }

    private func watchLockWake(_ on: Bool) {
        unwatch()
        guard on else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let dc = DistributedNotificationCenter.default()
        let snap: (Notification) -> Void = { [weak self] _ in self?.want = true }
        observers.append((ws, ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil, using: snap)))
        observers.append((ws, ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil, using: snap)))
        observers.append((dc, dc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: nil, using: snap)))
        observers.append((dc, dc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: nil, using: snap)))
    }

    private func unwatch() {
        for (c, o) in observers { c.removeObserver(o) }
        observers.removeAll()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let px = CMSampleBufferGetImageBuffer(sb) else { return }
        if motion, !want { detectMotion(px) }       // may raise `want` with byMotion = true
        guard want else { return }
        want = false
        let wasMotion = byMotion; byMotion = false
        let img = CIImage(cvPixelBuffer: px)
        guard let cg = ci.createCGImage(img, from: img.extent) else { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = f.string(from: Date())
        let rep = NSBitmapImageRep(cgImage: cg)
        if let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
            try? jpg.write(to: folder.appendingPathComponent("kiyo-\(stamp).jpg"))
        }
        let shot = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let pretty = DateFormatter(); pretty.dateFormat = "HH:mm:ss"
        DispatchQueue.main.async {
            self.shots += 1
            if wasMotion { self.moved += 1 }
            self.lastShot = shot
            self.lastAt = pretty.string(from: Date())
        }
    }

    /// Cheap frame-to-frame motion test on the capture queue: samples a coarse luma grid straight from
    /// the BGRA buffer (~6 Hz, a few hundred points) and raises `want` when the mean change crosses the
    /// sensitivity threshold. No capture while the scene is still, so an empty room writes almost nothing.
    private func detectMotion(_ px: CVPixelBuffer) {
        let now = Date()
        guard now.timeIntervalSince(lastMotionCheck) >= 0.15 else { return }
        lastMotionCheck = now
        CVPixelBufferLockBaseAddress(px, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(px) else { return }
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
        let row = CVPixelBufferGetBytesPerRow(px)
        let gw = 24, gh = 14
        let p = base.assumingMemoryBound(to: UInt8.self)
        var grid = [Float](repeating: 0, count: gw * gh)
        for gy in 0..<gh {
            let y = (gy * h) / gh + h / (gh * 2)
            for gx in 0..<gw {
                let x = (gx * w) / gw + w / (gw * 2)
                let o = y * row + x * 4                       // BGRA
                grid[gy * gw + gx] = 0.114 * Float(p[o]) + 0.587 * Float(p[o + 1]) + 0.299 * Float(p[o + 2])
            }
        }
        defer { lastGrid = grid }
        guard let prev = lastGrid else { return }
        var diff: Float = 0
        for i in 0..<grid.count { diff += abs(grid[i] - prev[i]) }
        diff /= Float(grid.count)                             // mean luma change, 0…255
        let threshold = 3 + (1 - Float(sensitivity)) * 12     // twitchy ~3 … calm ~15
        if diff >= threshold, now.timeIntervalSince(lastMotionShot) >= 1.5 {
            lastMotionShot = now
            byMotion = true
            want = true
        }
    }
}

struct StealthPanel: View {
    @ObservedObject var m: StudioModel
    @ObservedObject var g = StealthGuard.shared

    var body: some View {
        SectionHeader(title: "Stealth · Guard mode")
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Arm the Mac as a local security camera. While it is idle it watches, and saves a full-HD photo only when something moves — plus on wake and unlock. Still scene, nothing written. This Mac only: no cloud, no upload.")
                    .font(.system(size: 11)).foregroundStyle(Theme.text)

                // Honest limit, up front — the owner asked for the light off; here is the real story.
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 11))
                    Text("No software can turn the capture light off. On the Razer Kiyo the ring lights whenever it films (level is the physical dial — turn it to minimum for discretion); the Mac's built-in camera forces its green dot on in hardware. Guard mode records evidence and deters — it cannot film unseen.")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }

                HStack {
                    Button(g.armed ? "DISARM" : "ARM GUARD") { g.toggle() }
                        .buttonStyle(OutlineButtonStyle(color: g.armed ? .orange : Theme.neon))
                    Circle().fill(g.armed ? Color.orange : Theme.secondary.opacity(0.4)).frame(width: 8, height: 8)
                    Text(g.status).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.secondary)
                    Spacer()
                }

                Toggle(isOn: $g.motion) { Text("Capture when something moves").font(.system(size: 11)) }
                    .toggleStyle(.switch).disabled(g.armed)
                if g.motion {
                    HStack {
                        Text("Sensitivity").font(.system(size: 11)).foregroundStyle(Theme.text)
                        Slider(value: $g.sensitivity, in: 0...1).frame(width: 150).disabled(g.armed)
                        Text(g.sensitivity > 0.66 ? "high" : g.sensitivity < 0.33 ? "low" : "medium")
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.neon)
                    }
                }
                Toggle(isOn: $g.onWakeUnlock) { Text("Snap on wake and unlock").font(.system(size: 11)) }
                    .toggleStyle(.switch).disabled(g.armed)
                Toggle(isOn: $g.keepAwake) { Text("Keep watching after the screen sleeps").font(.system(size: 11)) }
                    .toggleStyle(.switch).disabled(g.armed)
                HStack {
                    Text("Also every").font(.system(size: 11)).foregroundStyle(Theme.text)
                    Slider(value: $g.intervalSec, in: 0...120, step: 5).frame(width: 150).disabled(g.armed)
                    Text(g.intervalSec < 1 ? "off" : "\(Int(g.intervalSec)) s").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.neon)
                }

                HStack(spacing: 12) {
                    if let s = g.lastShot {
                        Image(nsImage: s).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: 96, height: 54).clipped().cornerRadius(4)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.secondary.opacity(0.4)))
                    } else {
                        RoundedRectangle(cornerRadius: 4).fill(Theme.secondary.opacity(0.12)).frame(width: 96, height: 54)
                            .overlay(Text("no shot yet").font(.system(size: 9)).foregroundStyle(Theme.secondary))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(g.shots) this session · \(g.moved) on motion · \(g.count) saved").font(.system(size: 11)).foregroundStyle(Theme.text)
                        if !g.lastAt.isEmpty { Text("last at \(g.lastAt)").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.secondary) }
                    }
                    Spacer()
                    Button("OPEN FOLDER") { NSWorkspace.shared.open(g.folder) }
                        .buttonStyle(OutlineButtonStyle(color: Theme.secondary))
                }

                Text("Record only on devices you own. Where you live may require a notice or consent before recording other people. Shots stay in Application Support › KiyoStudio › Stealth until you delete them.")
                    .font(.system(size: 9)).foregroundStyle(Theme.secondary)
            }
        }
    }
}
