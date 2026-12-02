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
    @Published var intervalSec = 30.0      // periodic snapshot while armed (0 = only on triggers)
    @Published var onWakeUnlock = true     // snap on wake and on unlock
    @Published var keepAwake = true        // keep the system awake (display may sleep) so it keeps watching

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
        guard want, let px = CMSampleBufferGetImageBuffer(sb) else { return }
        want = false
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
            self.lastShot = shot
            self.lastAt = pretty.string(from: Date())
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
                Text("Arm the Mac as a local security camera. It saves a photo of whoever is at the keyboard — on wake, on unlock and on a timer — to this Mac only. No cloud, no upload.")
                    .font(.system(size: 11)).foregroundStyle(Theme.text)

                // Honest limit, up front.
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 11))
                    Text("The camera's indicator light is wired to the sensor in hardware and cannot be turned off in software. Guard mode records evidence and deters — it does not hide that the camera is on.")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }

                HStack {
                    Button(g.armed ? "DISARM" : "ARM GUARD") { g.toggle() }
                        .buttonStyle(OutlineButtonStyle(color: g.armed ? .orange : Theme.neon))
                    Circle().fill(g.armed ? Color.orange : Theme.secondary.opacity(0.4)).frame(width: 8, height: 8)
                    Text(g.status).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.secondary)
                    Spacer()
                }

                Toggle(isOn: $g.onWakeUnlock) { Text("Snap on wake and unlock").font(.system(size: 11)) }
                    .toggleStyle(.switch).disabled(g.armed)
                Toggle(isOn: $g.keepAwake) { Text("Keep watching after the screen sleeps").font(.system(size: 11)) }
                    .toggleStyle(.switch).disabled(g.armed)
                HStack {
                    Text("Every").font(.system(size: 11)).foregroundStyle(Theme.text)
                    Slider(value: $g.intervalSec, in: 0...120, step: 5).frame(width: 150).disabled(g.armed)
                    Text(g.intervalSec < 1 ? "triggers only" : "\(Int(g.intervalSec)) s").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.neon)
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
                        Text("\(g.shots) this session · \(g.count) saved").font(.system(size: 11)).foregroundStyle(Theme.text)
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
