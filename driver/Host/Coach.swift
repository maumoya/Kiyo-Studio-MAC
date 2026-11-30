// Screen Coach: aim the Kiyo at a screen you cannot capture (BIOS, firmware or OS update, installer,
// boot menu). On-device AI (Apple Vision: screen finder plus text reader) reads the screen, works out
// which step is showing, says the next step out loud and points at the line or key to press. It also
// supervises: error words, "do not power off" phases and stalls get a loud warning.
// It only watches and talks. It never presses a key, flashes or installs anything; you do every step.
// Frames stay in memory on this Mac; nothing is saved or sent.
import AVFoundation
import AppKit
import CoreImage
import SwiftUI
import Vision

struct CoachStep {
    let title: String
    let match: [String]          // lowercase words or phrases seen on screen; more hits wins
    let say: String
    let point: String?           // text on screen to point at
    let key: String              // what to press, shown big
}

struct CoachProcedure: Identifiable {
    let id: String
    let name: String
    let steps: [CoachStep]
}

enum Procedures {
    static let all: [CoachProcedure] = [
        CoachProcedure(id: "bios", name: "BIOS flash", steps: [
            CoachStep(title: "Start screen", match: ["press del", "press f2", "enter setup", "setup", "boot menu", "press f11"],
                      say: "Press Delete now, a few times, to open the BIOS setup.", point: "del", key: "DEL"),
            CoachStep(title: "BIOS main", match: ["main", "advanced", "boot", "security", "save & exit", "exit", "bios version"],
                      say: "You are in the BIOS. Use the arrow keys to open the Advanced or Tools tab with the flash tool.", point: "advanced", key: "→"),
            CoachStep(title: "Flash tool", match: ["flash", "m-flash", "ez flash", "q-flash", "bios update", "uefi", "instant flash"],
                      say: "Select the BIOS flash tool and press Enter.", point: "flash", key: "ENTER"),
            CoachStep(title: "Pick the drive", match: ["fs0", "fs1", "file system", "usb", "select drive", "storage"],
                      say: "Pick your USB stick, the one with the BIOS file, and press Enter.", point: "fs0", key: "ENTER"),
            CoachStep(title: "Pick the file", match: [".bin", ".rom", ".cap", "select file", "file name", ".fd"],
                      say: "Highlight the BIOS file for your exact model, then press Enter. Check the name twice.", point: ".bin", key: "ENTER"),
            CoachStep(title: "Confirm", match: ["are you sure", "confirm", "yes", "no", "proceed", "update bios"],
                      say: "Read the question. If the model and file are right, choose Yes and press Enter.", point: "yes", key: "← ENTER"),
            CoachStep(title: "Flashing", match: ["flashing", "updating", "erasing", "writing", "verifying", "programming", "do not"],
                      say: "Flashing now. Hands off. Do not turn off the power or unplug anything until it says done.", point: nil, key: "HANDS OFF"),
            CoachStep(title: "Done", match: ["complete", "completed", "success", "successfully", "restart", "reboot", "done"],
                      say: "The update finished. Let it restart on its own. The first boot can take a few minutes.", point: nil, key: "WAIT"),
        ]),
        CoachProcedure(id: "mac", name: "macOS update", steps: [
            CoachStep(title: "Software Update", match: ["software update", "update now", "upgrade now", "macos"],
                      say: "Click Update Now. Keep the Mac plugged in.", point: "update now", key: "CLICK"),
            CoachStep(title: "Agree", match: ["agree", "terms", "license"], say: "Read the terms, then click Agree.", point: "agree", key: "CLICK"),
            CoachStep(title: "Password", match: ["password", "enter your", "administrator"],
                      say: "Type your Mac password yourself. I will not read or say it.", point: nil, key: "TYPE"),
            CoachStep(title: "Downloading", match: ["downloading", "preparing", "remaining", "estimating"],
                      say: "Downloading and preparing. You can keep working. Keep it plugged in.", point: nil, key: "WAIT"),
            CoachStep(title: "Restart", match: ["restart now", "restart", "will restart"], say: "Save your work, then click Restart.", point: "restart", key: "CLICK"),
            CoachStep(title: "Installing", match: ["installing", "minutes", "about", "apple"],
                      say: "Installing. Hands off. Do not close the lid or unplug it.", point: nil, key: "HANDS OFF"),
        ]),
        CoachProcedure(id: "windows", name: "Windows update", steps: [
            CoachStep(title: "Windows Update", match: ["windows update", "check for updates", "updates available"],
                      say: "Click Check for updates, or Download and install.", point: "download", key: "CLICK"),
            CoachStep(title: "Downloading", match: ["downloading", "installing -", "pending", "%"],
                      say: "Downloading. Keep it plugged in.", point: nil, key: "WAIT"),
            CoachStep(title: "Restart", match: ["restart now", "restart required", "schedule the restart"],
                      say: "Save your work, then click Restart now.", point: "restart now", key: "CLICK"),
            CoachStep(title: "Working on updates", match: ["working on updates", "don't turn off", "do not turn off", "getting windows ready"],
                      say: "Windows is installing. Hands off. Do not turn off the computer.", point: nil, key: "HANDS OFF"),
        ]),
        CoachProcedure(id: "installer", name: "Any installer", steps: [
            CoachStep(title: "Welcome", match: ["welcome", "setup wizard", "continue", "next"], say: "Read it, then click Next or Continue.", point: "next", key: "CLICK"),
            CoachStep(title: "License", match: ["license", "agreement", "i agree", "accept"], say: "Read the license. Click I agree if you accept it.", point: "agree", key: "CLICK"),
            CoachStep(title: "Options", match: ["destination", "location", "custom", "typical", "components"],
                      say: "Keep the default options unless you know you need others, then Next.", point: "next", key: "CLICK"),
            CoachStep(title: "Installing", match: ["installing", "copying", "please wait", "%"], say: "Installing. Wait for it to finish.", point: nil, key: "WAIT"),
            CoachStep(title: "Finish", match: ["finish", "completed", "close", "success"], say: "Done. Click Finish.", point: "finish", key: "CLICK"),
        ]),
    ]
}

final class ScreenCoach: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var on = false
    @Published var procedure = "bios"
    @Published var stepIndex = -1
    @Published var key = ""
    @Published var line = "Aim the Kiyo at the screen. Fill the picture with it."
    @Published var alert = ""                 // red banner: error or hands-off
    @Published var seen: [String] = []        // text read on screen, top first
    @Published var keys: [String] = []        // keys the screen mentions
    @Published var quad: [CGPoint] = []       // screen corners, normalised, origin top-left
    @Published var target: CGPoint?           // pointer, normalised, origin top-left
    @Published var log: [String] = []
    @Published var voice = true

    private let output = AVCaptureVideoDataOutput()
    private let q = DispatchQueue(label: "studio.coach")
    private let synth = AVSpeechSynthesizer()
    private let ci = CIContext()
    private var last = Date.distantPast
    private var busy = false
    private var candidate = -2, streak = 0
    private var lastSaid = "", stepSince = Date(), stalledSaid = false, started = Date()
    private weak var session: AVCaptureSession?

    var steps: [CoachStep] { Procedures.all.first { $0.id == procedure }?.steps ?? [] }

    func start(_ session: AVCaptureSession) {
        self.session = session
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: q)
        session.beginConfiguration()
        if !session.outputs.contains(output), session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        on = true; stepIndex = -1; alert = ""; log = []; started = Date(); stepSince = Date(); lastSaid = ""
        note("Coach on: \(Procedures.all.first { $0.id == procedure }?.name ?? procedure)")
        speak("Screen coach is on. Aim the camera at the screen.")
    }

    func stop() {
        on = false
        if let s = session { s.beginConfiguration(); s.removeOutput(output); s.commitConfiguration() }
        synth.stopSpeaking(at: .immediate)
        quad = []; target = nil; key = ""; alert = ""
        line = "Coach is off."
        note("Coach off")
    }

    // MARK: frames (two a second is plenty for a screen)
    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        guard on, !busy, Date().timeIntervalSince(last) > 0.5, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        busy = true; last = Date()
        defer { busy = false }
        let img = CIImage(cvPixelBuffer: pb)
        let ext = img.extent

        // 1. Find the screen (largest bright rectangle) and flatten it.
        let rr = VNDetectRectanglesRequest()
        rr.minimumSize = 0.25; rr.maximumObservations = 1; rr.minimumConfidence = 0.6
        rr.minimumAspectRatio = 0.4; rr.quadratureTolerance = 25
        try? VNImageRequestHandler(ciImage: img).perform([rr])
        var flat = img
        var corners: [CGPoint] = []              // normalised, origin bottom-left (Vision)
        if let r = rr.results?.first {
            corners = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft]
            let px = { (p: CGPoint) in CIVector(cgPoint: CGPoint(x: p.x * ext.width, y: p.y * ext.height)) }
            if let f = CIFilter(name: "CIPerspectiveCorrection", parameters: [
                kCIInputImageKey: img, "inputTopLeft": px(r.topLeft), "inputTopRight": px(r.topRight),
                "inputBottomRight": px(r.bottomRight), "inputBottomLeft": px(r.bottomLeft)])?.outputImage {
                flat = f
            }
        }

        // 2. Read the text.
        let tr = VNRecognizeTextRequest()
        tr.recognitionLevel = .accurate; tr.usesLanguageCorrection = false
        guard let cg = ci.createCGImage(flat, from: flat.extent) else { return }
        try? VNImageRequestHandler(cgImage: cg).perform([tr])
        let obs = (tr.results ?? []).compactMap { o -> (String, CGRect)? in
            guard let t = o.topCandidates(1).first, t.confidence > 0.3 else { return nil }
            return (t.string, o.boundingBox)
        }.sorted { $0.1.midY > $1.1.midY }
        let text = obs.map { $0.0.lowercased() }
        let all = text.joined(separator: " \n ")

        // 3. Which step? Most phrase hits wins; later steps win ties (screens repeat earlier words).
        var best = -1, bestScore = 0
        for (i, s) in steps.enumerated() {
            let score = s.match.reduce(0) { $0 + (all.contains($1) ? 1 : 0) }
            if score > 0, score >= bestScore { best = i; bestScore = score }
        }
        // 4. Supervision rules, whatever the procedure.
        let errorWords = ["error", "failed", "failure", "invalid", "mismatch", "not found", "corrupt", "checksum"]
        let handsOff = ["do not turn off", "don't turn off", "do not power", "do not remove", "do not unplug",
                        "flashing", "erasing", "programming", "working on updates", "verifying"]
        let errLine = obs.first { o in errorWords.contains { o.0.lowercased().contains($0) } }?.0
        let isHandsOff = handsOff.contains { all.contains($0) }
        let keysSeen = Self.keys(in: obs.map(\.0))

        // Map a point in the flat screen back to camera coordinates through the four corners.
        func toCamera(_ p: CGPoint) -> CGPoint {
            guard corners.count == 4 else { return CGPoint(x: p.x, y: 1 - p.y) }
            let (tl, tr2, br, bl) = (corners[0], corners[1], corners[2], corners[3])
            let top = CGPoint(x: tl.x + (tr2.x - tl.x) * p.x, y: tl.y + (tr2.y - tl.y) * p.x)
            let bot = CGPoint(x: bl.x + (br.x - bl.x) * p.x, y: bl.y + (br.y - bl.y) * p.x)
            let v = CGPoint(x: bot.x + (top.x - bot.x) * p.y, y: bot.y + (top.y - bot.y) * p.y)
            return CGPoint(x: v.x, y: 1 - v.y)
        }
        var point: CGPoint?
        if best >= 0, let want = steps[best].point,
           let hit = obs.first(where: { $0.0.lowercased().contains(want) }) {
            point = toCamera(CGPoint(x: hit.1.midX, y: hit.1.midY))
        }
        let quadTop = corners.map { CGPoint(x: $0.x, y: 1 - $0.y) }

        DispatchQueue.main.async {
            guard self.on else { return }
            self.quad = quadTop
            self.seen = Array(obs.map(\.0).prefix(8))
            self.keys = keysSeen
            self.target = point
            // Stable for two reads before the coach changes step.
            if best == self.candidate { self.streak += 1 } else { self.candidate = best; self.streak = 1 }
            if self.streak >= 2, best != self.stepIndex {
                if best >= 0 {
                    let s = self.steps[best]
                    self.stepIndex = best; self.key = s.key; self.line = s.say; self.stepSince = Date(); self.stalledSaid = false
                    self.note("Step \(best + 1): \(s.title)")
                    self.speak(s.say)
                } else if !obs.isEmpty, self.stepIndex < 0 {
                    let head = obs.first!.0
                    let k = keysSeen.isEmpty ? "" : " Keys on screen: \(keysSeen.joined(separator: ", "))."
                    self.line = "I see “\(head)”.\(k) Pick the procedure that matches, or follow the keys."
                    self.speak("I see \(head).\(k)")
                }
            }
            if let e = errLine {
                if self.alert != "ERROR: \(e)" {
                    self.alert = "ERROR: \(e)"; self.note("Error seen: \(e)")
                    self.speak("Stop. I see an error: \(e). Do not restart. Take a photo of the screen and read it before you go on.", force: true)
                }
            } else if isHandsOff {
                if self.alert != "HANDS OFF — do not power off" {
                    self.alert = "HANDS OFF — do not power off"; self.note("Hands-off phase")
                }
                if Date().timeIntervalSince(self.stepSince) > 900, !self.stalledSaid {
                    self.stalledSaid = true; self.note("Long wait (15 min)")
                    self.speak("This is taking long, but that can be normal. Still do not power off. Wait at least 30 more minutes.", force: true)
                }
            } else {
                self.alert = ""
            }
        }
    }

    static func keys(in lines: [String]) -> [String] {
        let pat = try! NSRegularExpression(pattern: #"\b(F(?:1[0-2]|[1-9])|DEL(?:ETE)?|ESC|ENTER|TAB|Y/N)\b"#, options: [.caseInsensitive])
        var out: [String] = []
        for l in lines {
            for m in pat.matches(in: l, range: NSRange(l.startIndex..., in: l)) {
                if let r = Range(m.range, in: l) { let k = l[r].uppercased(); if !out.contains(k) { out.append(k) } }
            }
        }
        return Array(out.prefix(6))
    }

    func speak(_ s: String, force: Bool = false) {
        guard voice, force || s != lastSaid else { return }
        lastSaid = s
        if force { synth.stopSpeaking(at: .immediate) }
        let u = AVSpeechUtterance(string: s); u.rate = 0.48
        synth.speak(u)
    }

    func repeatStep() { lastSaid = ""; speak(line, force: true) }

    private func note(_ s: String) {
        let t = Int(Date().timeIntervalSince(started))
        log.insert(String(format: "%02d:%02d  ", t / 60, t % 60) + s, at: 0)
        if log.count > 40 { log.removeLast() }
    }
}

/// Screen outline and the pointer, drawn over the live picture.
struct CoachOverlay: View {
    @ObservedObject var c: ScreenCoach
    var aspect: CGFloat = 16.0 / 9.0

    var body: some View {
        GeometryReader { g in
            // The preview is aspect-fit inside the view.
            let w = min(g.size.width, g.size.height * aspect), h = w / aspect
            let ox = (g.size.width - w) / 2, oy = (g.size.height - h) / 2
            let map = { (p: CGPoint) in CGPoint(x: ox + p.x * w, y: oy + p.y * h) }
            ZStack {
                if c.quad.count == 4 {
                    Path { p in p.addLines(c.quad.map(map)); p.closeSubpath() }
                        .stroke(Theme.neon, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                }
                if let t = c.target {
                    let p = map(t)
                    Circle().stroke(Color.yellow, lineWidth: 4).frame(width: 54, height: 54).position(p)
                        .shadow(color: .yellow.opacity(0.8), radius: 8)
                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: 26)).foregroundStyle(.yellow)
                        .position(x: p.x, y: p.y - 46)
                }
                VStack {
                    Spacer()
                    if !c.alert.isEmpty {
                        Text(c.alert).font(.system(size: 15, weight: .black)).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Theme.danger).clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    HStack(alignment: .center, spacing: 12) {
                        if !c.key.isEmpty {
                            Text(c.key).font(.system(size: 22, weight: .black, design: .monospaced))
                                .foregroundStyle(.black).padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Color.yellow).clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        Text(c.line).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                            .lineLimit(3)
                    }
                    .padding(12).background(.black.opacity(0.72)).clipShape(RoundedRectangle(cornerRadius: 8))
                    .padding(.bottom, 54)
                }
                .padding(.horizontal, 30)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The folder Kiyo Studio and the camera share for your own background.
enum MediaFolder {
    static let kinds = ["jpg", "jpeg", "png", "heic", "tif", "tiff", "gif", "mp4", "mov", "m4v"]
    static func ext(mime: String, url: URL) -> String? {
        let map = ["image/jpeg": "jpg", "image/png": "png", "image/heic": "heic", "image/gif": "gif",
                   "image/tiff": "tiff", "video/mp4": "mp4", "video/quicktime": "mov", "video/x-m4v": "m4v"]
        if let e = map[mime] { return e }
        let e = url.pathExtension.lowercased()
        return kinds.contains(e) && (mime.isEmpty || mime == "application/octet-stream") ? e : nil
    }
    static let galleries: [(String, String)] = [
        ("Zoom backgrounds", "https://www.zoom.com/en/products/virtual-meetings/features/virtual-background-library/"),
        ("Microsoft Teams backgrounds", "https://adoption.microsoft.com/en-us/microsoft-teams/custom-backgrounds-gallery/"),
        ("Unsplash (free photos)", "https://unsplash.com/s/photos/virtual-background"),
    ]
}
