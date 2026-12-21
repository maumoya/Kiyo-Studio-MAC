// Kiyo Studio: the window. Live preview of the Kiyo Pro camera, the real camera's controls (through kiyoctl),
// the AI effects (sent to the camera), profiles with Save/Revert/Reset and backups, and app settings.
import SwiftUI
import AppKit
import AVFoundation
import ServiceManagement
import UniformTypeIdentifiers

/// Hardware controls shown in the CAMERA tab, in this order.
let hwControls: [(key: String, label: String)] = [
    ("brightness", "Brightness"), ("contrast", "Contrast"), ("saturation", "Saturation"),
    ("sharpness", "Sharpness"), ("gain", "Gain"), ("white-balance-temp", "White balance"),
    ("exposure-time-abs", "Exposure time"), ("focus-abs", "Focus"), ("zoom-abs", "Zoom"),
]

final class StudioModel: ObservableObject {
    @Published var fx = FXSettings() { didSet { if fx != oldValue { pushFX() } } }
    @Published var saved = FXSettings()            // what Revert goes back to
    @Published var hw: [String: Kiyoctl.Control] = [:]
    @Published var hwCamera = "No Razer Kiyo found"
    @Published var cameras: [(index: String, name: String, id: String, note: String, supported: Bool)] = []
    @Published var hwDevice = Kiyoctl.device    // which camera the hardware controls drive ("" = kiyoctl's pick)
    @Published var backupList: [Profiles.Backup] = []
    @Published var usb = ""                     // "USB 2 (480 Mb/s)" from kiyoctl info
    @Published var usbSlow = false              // a USB 3 camera linked at USB 2 (kiyoctl info "usbslow")
    @Published var caps: [CamCap] = []          // what the real camera can do (0.4 scan)
    @Published var capsCamera = ""
    @Published var firmware = "n/a"
    @Published var extStatus = "Kiyo Pro camera: checking…"
    @Published var extReady = false
    @Published var live: [String: Any] = [:]
    @Published var profile = "Default"
    @Published var profiles: [String] = []
    @Published var message = ""
    @Published var flashOn = FXLink.read("kpv ") != "on"   // ring light lit = the real Kiyo is filming
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var showMenuBarIcon = UserDefaults.standard.object(forKey: "ShowMenuBarIcon") as? Bool ?? true
    @Published var tab = "CAMERA"
    @Published var needsRestart = false
    /// What macOS says about the camera extension (OSSystemExtension properties), so the pill never guesses.
    enum ExtSystem { case unknown, missing, awaitingApproval, enabled }
    @Published var extSystem = ExtSystem.unknown
    var onCheckExtension: () -> Void = {}
    /// Picks INSTALL CAMERA or REMOVE CAMERA. Until macOS answers, a camera that answers counts as installed.
    var cameraInstalled: Bool { extSystem == .enabled || (extSystem == .unknown && extReady) }
    private var ticks = 0
    /// Install progress: 0 idle, 1 asked macOS, 2 waiting for your OK, 3 installed, 4 running.
    @Published var installStage = 0
    @Published var latest = ""          // newest version on GitHub, e.g. "0.3.0"
    @Published var latestNotes: [String] = []
    let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    let appBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    /// What this version brings (from CHANGELOG.md).
    static let whatsNew = [
        "0.5: CHECK tab: live heuristic score for a generated or swapped face in a call window (never proof; frames stay on this Mac)",
        "0.4: STYLE tab (was FUN + LOOKS): six original characters that follow your mouth, eyes and brows",
        "0.4: Try-on: skin tone, haircut and colour, clothes",
        "0.4: Cosmetic skin view (texture, evenness); not a medical check",
        "0.4: Camera scan shows only the controls your camera has; Fast or Best quality",
        "0.4: Picture badges stay inside the video",
        "Kiyo Pro virtual camera with on-device effects",
        "0.4.1: CAMERA tab: pick any camera (USB, built-in, Continuity) to feed Kiyo Pro; TEST and COMPARE panels",
        "Film with any listed camera (CAMERA > Source)",
        "Backgrounds: blur, scenes, your own file or link",
        "Background gallery: Zoom and Microsoft pictures in one click",
        "Mirror, eye contact, follow me, Screen Coach switches",
        "Redrawn dog, cat, bunny skins; shades, crown, gestures",
        "Fewer false tears",
        "Effect chips: click to open, X to turn off",
        "Version, update and install progress here",
    ]
    let preview = CamPreview()
    let coach = ScreenCoach()
    let check = CallCheck()
    private var coachSaved: FXSettings?
    @Published var mediaLink = ""
    @Published var mediaBusy = false
    let gallery = Gallery()
    var onInstall: () -> Void = {}
    var onRemove: () -> Void = {}
    var onUninstall: () -> Void = {}

    private let work = DispatchQueue(label: "studio.work")
    private var pending: [String: DispatchWorkItem] = [:]
    private var fxItem: DispatchWorkItem?
    private var kiyoPresent = false
    private var timer: Timer?

    init() {
        profiles = Profiles.names()
        if let s = Profiles.load(profile) { fx = s; saved = s }
        refreshHardware()
        // Plug and wake: put the saved profile back on the camera.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in self?.reapply("wake") }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        preview.start()
        check.shared = preview.session
    }

    // MARK: camera links

    private func tick() {
        ticks += 1
        work.async {
            let status = FXLink.read("kst ")
            let fw = kiyoFirmware()
            DispatchQueue.main.async {
                if let s = status, let d = s.data(using: .utf8),
                   let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    self.live = j; self.extReady = true; if self.installStage != 0 && !self.needsRestart { self.installStage = 4 }
                    self.extStatus = "Kiyo Pro camera: on"
                } else {
                    self.live = [:]; self.extReady = false
                    self.extStatus = "Kiyo Pro camera: " + self.extLabel()
                    // Not answering: ask macOS every 5 s so the pill follows install, approval and removal.
                    if self.ticks % 5 == 0 { self.onCheckExtension() }
                }
                let present = fw != nil
                self.firmware = fw ?? "n/a"
                if present && !self.kiyoPresent { self.reapply("plug") }
                self.kiyoPresent = present
                if !self.preview.running && self.extReady { self.preview.start() }
            }
        }
    }

    /// The pill when the camera does not answer: the device being listed wins, then what macOS reports.
    private func extLabel() -> String {
        if FXLink.stream() != nil || AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video,
            position: .unspecified).devices.contains(where: { $0.uniqueID == kiyoDeviceUID }) { return "idle" }
        if needsRestart { return "restart needed" }
        switch extSystem {
        case .awaitingApproval: return "needs approval"
        // Enabled but never listed: macOS starts a swapped camera extension only at boot.
        case .enabled: return ticks > 20 ? "restart needed" : "starting"
        case .missing: return "not installed"
        case .unknown: return "checking…"
        }
    }

    func reapply(_ why: String) {
        work.async {
            Kiyoctl.run(["load"])
            FXLink.write(self.fx.json)
            DispatchQueue.main.async { self.message = "Profile re-applied after \(why)"; self.refreshHardware() }
        }
    }

    private func pushFX() {
        fxItem?.cancel()
        let json = fx.json
        let item = DispatchWorkItem { FXLink.write(json) }
        fxItem = item
        work.asyncAfter(deadline: .now() + 0.05, execute: item)
    }

    func refreshHardware() {
        work.async {
            let r = Kiyoctl.show(), cams = Kiyoctl.cameras(), sc = Caps.scan()
            let info = Kiyoctl.run(["info"]).out.split(separator: "\n")
            let usb = info.first { $0.hasPrefix("usb ") }.map { $0.dropFirst(3).trimmingCharacters(in: .whitespaces) } ?? ""
            // Only a USB 3 camera on a slower link is worth a warning (kiyoctl 0.4+: "usbslow yes").
            let slow = info.contains { $0.hasPrefix("usbslow") && $0.contains("yes") }
            DispatchQueue.main.async {
                self.cameras = cams; self.usb = usb; self.usbSlow = slow
                self.caps = sc.caps; self.capsCamera = sc.camera
                if let r { self.hw = r.controls; self.hwCamera = r.camera } else { self.hw = [:] }
            }
        }
    }

    func setHW(_ key: String, _ v: Int) {
        hw[key]?.value = v
        pending[key]?.cancel()
        let item = DispatchWorkItem { Kiyoctl.run(["set", key, String(v)]) }
        pending[key] = item
        work.asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    func hwBinding(_ key: String) -> Binding<Double> {
        Binding(get: { Double(self.hw[key]?.value ?? 0) }, set: { self.setHW(key, Int($0.rounded())) })
    }

    func hwAuto(_ key: String) -> Bool { (hw[key]?.value ?? 0) != 0 }

    /// Screen Focus Memory: `kiyoctl preset screen save` keeps the current manual focus and exposure for filming a
    /// screen; `kiyoctl preset screen` puts them back (~/.kiyoctl-screen). Save refuses while auto focus is on.
    func screenFocus(save: Bool) {
        let t0 = Date()
        work.async {
            let r = Kiyoctl.run(save ? ["preset", "screen", "save"] : ["preset", "screen"])
            let secs = Date().timeIntervalSince(t0)
            DispatchQueue.main.async {
                let line = r.out.split(separator: "\n").first.map(String.init) ?? ""
                self.message = (r.code == 0 ? line : "Screen focus: " + (line.isEmpty ? "kiyoctl error \(r.code)" : line))
                    + String(format: " (%.1f s)", secs)
                self.refreshHardware()
            }
        }
    }

    /// One-shot lock: the camera meters exposure (or white balance) once, then holds it. Uses `kiyoctl autoexpose` /
    /// `autowb`; an older kiyoctl without them gets the same steps through get/set.
    func lockAuto(wb: Bool) {
        let mode = wb ? "auto-white-balance-temp" : "auto-exposure-mode", val = wb ? "white-balance-temp" : "exposure-time-abs"
        let t0 = Date()
        work.async {
            var r = Kiyoctl.run([wb ? "autowb" : "autoexpose"])
            if r.code == 2 {   // kiyoctl before 0.5: no such command
                Kiyoctl.run(["set", mode, wb ? "1" : "8"]); Thread.sleep(forTimeInterval: 1.5)
                let v = Kiyoctl.run(["get", val]).out.trimmingCharacters(in: .whitespacesAndNewlines)
                Kiyoctl.run(["set", mode, wb ? "0" : "1"]); r = Kiyoctl.run(["set", val, v])
                r.out = r.code == 0 ? "\(wb ? "white balance" : "exposure") locked at \(v)" : r.out
            }
            let secs = Date().timeIntervalSince(t0)
            DispatchQueue.main.async {
                self.message = (r.out.split(separator: "\n").first.map(String.init) ?? "") + String(format: " (%.1f s)", secs)
                self.refreshHardware()
            }
        }
    }

    // MARK: profiles

    func save() {
        let name = profile, fx = fx
        work.async {
            Profiles.save(name, fx: fx)
            DispatchQueue.main.async {
                self.saved = fx; self.profiles = Profiles.names()
                self.message = "Saved “\(name)” (old copy kept in backups)"
            }
        }
    }

    func revert() {
        fx = saved
        work.async {
            let hwFile = Profiles.dir.appendingPathComponent(self.profile + ".kiyoctl").path
            if FileManager.default.fileExists(atPath: hwFile) { Kiyoctl.run(["load", hwFile]) }
            DispatchQueue.main.async { self.message = "Back to the saved “\(self.profile)”"; self.refreshHardware() }
        }
    }

    func reset() {
        fx = FXSettings()
        work.async {
            for (k, _) in hwControls { Kiyoctl.run(["set", k, "default"]) }
            Kiyoctl.run(["focus", "197"])   // straight-lens focus
            DispatchQueue.main.async { self.message = "Reset to defaults (not saved yet)"; self.refreshHardware() }
        }
    }

    func switchProfile(_ name: String) {
        profile = name
        work.async {
            let s = Profiles.load(name)
            DispatchQueue.main.async {
                if let s { self.fx = s; self.saved = s }
                self.message = "Loaded “\(name)”"; self.refreshHardware()
            }
        }
    }

    func newProfile() {
        let a = NSAlert(); a.messageText = "New profile name"
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24)); a.accessoryView = f
        a.addButton(withTitle: "Create"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let n = f.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        guard !n.isEmpty else { return }
        profile = n; save()
    }

    // MARK: screen coach: a clean, unmirrored picture while it reads the screen
    func startCoach() {
        coachSaved = fx
        var c = fx; c.mirror = false; c.bg = "none"; c.skin = "none"; c.eyes = false; c.frame = false; c.light = "natural"
        fx = c
        coach.start(preview.session)
    }
    func stopCoach() {
        coach.stop()
        if let s = coachSaved { fx = s; coachSaved = nil }
    }

    // MARK: custom background: copy into the app group folder the camera may read
    func useMedia(_ src: URL) {
        guard let dir = SharedMedia.folder else { message = "The shared picture folder is missing. Reinstall Kiyo Studio."; return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            let ext = src.pathExtension.lowercased()
            guard MediaFolder.kinds.contains(ext) else { message = "Use a JPG, PNG, HEIC, MP4 or MOV file."; return }
            let stamp = String(Int(Date().timeIntervalSince1970))
            let name = "bg-\(stamp).\(ext)"
            for old in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where old.hasPrefix("bg-") {
                try? fm.removeItem(at: dir.appendingPathComponent(old))
            }
            let dst = dir.appendingPathComponent(name)
            try fm.copyItem(at: src, to: dst)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dst.path)
            fx.media = "\(name)?\(stamp)"; fx.bg = "custom"
            message = "Background set: \(src.lastPathComponent)"
        } catch { message = "Could not use that file: \(error.localizedDescription)" }
    }

    func chooseMedia() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image, .movie, .mpeg4Movie, .quickTimeMovie]
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { useMedia(u) }
    }

    /// Imports a .cube 3D colour LUT: validates it, copies it into the shared folder, and turns it on.
    func useLUT(_ src: URL) {
        guard let dir = SharedMedia.folder else { message = "The shared folder is missing. Reinstall Kiyo Studio."; return }
        let fm = FileManager.default
        do {
            guard src.pathExtension.lowercased() == "cube" else { message = "Pick a .cube LUT file."; return }
            guard let text = try? String(contentsOf: src, encoding: .utf8), CubeLUT.parse(text) != nil else {
                message = "That .cube file is not a usable 3D LUT (needs LUT_3D_SIZE 2–64 and matching RGB rows)."; return
            }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            let stamp = String(Int(Date().timeIntervalSince1970))
            let name = "lut-\(stamp).cube"
            for old in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where old.hasPrefix("lut-") {
                try? fm.removeItem(at: dir.appendingPathComponent(old))
            }
            let dst = dir.appendingPathComponent(name)
            try fm.copyItem(at: src, to: dst)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dst.path)
            fx.lut = "\(name)?\(stamp)"
            message = "LUT set: \(src.lastPathComponent)"
        } catch { message = "Could not use that LUT: \(error.localizedDescription)" }
    }

    func chooseLUT() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { useLUT(u) }
    }

    /// Turns the imported LUT off (keeps the file so it can be re-enabled is not needed — clears the setting).
    func clearLUT() { fx.lut = "" }

    /// Downloads a picture or video from a link you paste (for example from the Zoom or Microsoft gallery).
    func downloadMedia() {
        guard let url = URL(string: mediaLink.trimmingCharacters(in: .whitespaces)), url.scheme == "https" else {
            message = "Paste an https link to a picture or video."; return
        }
        downloadMedia(from: url)
    }

    /// A gallery picture: download the full file, use it, and say where it came from.
    func useGallery(_ item: GalleryItem, credit: String) {
        downloadMedia(from: item.full, label: item.name, credit: credit)
    }

    func downloadMedia(from url: URL, label: String? = nil, credit: String = "") {
        mediaBusy = true; message = "Downloading\(label.map { " \($0)" } ?? "")…"
        URLSession.shared.downloadTask(with: url) { tmp, resp, err in
            DispatchQueue.main.async {
                self.mediaBusy = false
                guard let tmp, let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                    self.message = "Download failed: \(err?.localizedDescription ?? "server said no")"; return
                }
                let mime = (http.mimeType ?? "").lowercased()
                let ext = MediaFolder.ext(mime: mime, url: url)
                let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
                guard let ext, size > 0, size < 300_000_000 else {
                    self.message = "That link is not a picture or video file (\(mime.isEmpty ? "unknown" : mime))."; return
                }
                let named = tmp.deletingLastPathComponent().appendingPathComponent("kiyo-dl-\(UUID().uuidString).\(ext)")
                try? FileManager.default.moveItem(at: tmp, to: named)
                self.useMedia(named)
                try? FileManager.default.removeItem(at: named)
                if let label, self.fx.bg == "custom" {
                    self.message = "Background set: \(label)" + (credit.isEmpty ? "" : ". \(credit)")
                }
            }
        }.resume()
    }

    /// Shows macOS's own Restart dialog (you confirm it there).
    func askRestart() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "tell application \"loginwindow\" to «event aevtrrst»"]
        try? p.run()
    }

    func openBackups() { NSWorkspace.shared.open(Profiles.backups) }
    func loadBackups() { backupList = Array(Profiles.list().prefix(20)) }
    func restoreBackup(_ b: Profiles.Backup) {
        work.async {
            let f = Profiles.restore(b)
            DispatchQueue.main.async {
                if let f { self.fx = f; self.saved = f }
                self.profile = b.profile
                self.message = "Restored \(b.profile) from \(b.date.formatted(date: .abbreviated, time: .shortened))"
                self.loadBackups(); self.refreshHardware()
            }
        }
    }
    /// Point the hardware controls at one plugged-in camera (kiyoctl -d), then re-read its controls.
    func driveHardware(_ index: String) {
        Kiyoctl.device = index; hwDevice = index
        refreshHardware()
    }

    // MARK: app

    func toggleLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { message = "Launch at login: \(error.localizedDescription)" }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Shows or hides the menu bar icon at once. The Dock icon (or opening the app again) still opens the window.
    func toggleMenuBarIcon(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "ShowMenuBarIcon")
        showMenuBarIcon = on
        Controller.shared?.statusItem?.isVisible = on
    }

    func checkUpdate() {
        message = "Checking for updates…"
        let mine = appVersion
        let url = URL(string: "https://api.github.com/repos/maumoya/Kiyo-Studio-MAC/releases/latest")!
        URLSession.shared.dataTask(with: url) { d, _, _ in
            let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let tag = j?["tag_name"] as? String
            let body = (j?["body"] as? String ?? "").split(separator: "\n")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-* \r")) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
            DispatchQueue.main.async {
                guard let tag else { self.message = "Could not reach GitHub"; return }
                let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
                self.latest = latest
                self.latestNotes = Array(body.prefix(6))
                self.message = latest.compare(mine, options: .numeric) == .orderedDescending
                    ? "Update available: \(tag) (you have \(mine))" : "Up to date (\(mine))"
            }
        }.resume()
    }

    /// Active effects shown on the picture: tap opens the tab, X turns it off.
    var activeEffects: [ActiveFX] {
        var e: [ActiveFX] = []
        if fx.bg != "none" {
            e.append(ActiveFX(label: fx.bg == "blur" ? "BLUR" : fx.bg == "custom" ? "MY BACKGROUND" : fx.scene.uppercased(),
                              tab: "EFFECTS") { $0.bg = "none" })
        }
        if fx.frame { e.append(ActiveFX(label: "FRAMING", tab: "EFFECTS") { $0.frame = false }) }
        if fx.eyes { e.append(ActiveFX(label: "EYE CONTACT", tab: "EFFECTS") { $0.eyes = false }) }
        if fx.light != "natural" { e.append(ActiveFX(label: fx.light.uppercased(), tab: "EFFECTS") { $0.light = "natural" }) }
        if fx.skin != "none" { e.append(ActiveFX(label: fx.skin.uppercased(), tab: "STYLE") { $0.skin = "none" }) }
        if fx.mirror { e.append(ActiveFX(label: "MIRROR", tab: "EFFECTS") { $0.mirror = false }) }
        if fx.character != "none" { e.append(ActiveFX(label: fx.character.uppercased(), tab: "STYLE") { $0.character = "none" }) }
        if fx.tone != "none" { e.append(ActiveFX(label: "TONE", tab: "STYLE") { $0.tone = "none" }) }
        if fx.hair != "none" { e.append(ActiveFX(label: "HAIR", tab: "STYLE") { $0.hair = "none" }) }
        if fx.outfit != "none" { e.append(ActiveFX(label: fx.outfit.uppercased(), tab: "STYLE") { $0.outfit = "none" }) }
        if fx.skinView != "off" { e.append(ActiveFX(label: "SKIN VIEW", tab: "STYLE") { $0.skinView = "off" }) }
        if fx.overlay != "none" { e.append(ActiveFX(label: "\(fx.overlay.uppercased()) FRAME", tab: "STYLE") { $0.overlay = "none" }) }
        if fx.skinMetrics { e.append(ActiveFX(label: "SKIN METRICS", tab: "STYLE") { $0.skinMetrics = false }) }
        if !fx.lut.isEmpty { e.append(ActiveFX(label: "LUT", tab: "STYLE") { $0.lut = "" }) }
        return e
    }
}

// MARK: views

struct StudioView: View {
    @ObservedObject var m: StudioModel
    @ObservedObject var preview: CamPreview
    @ObservedObject private var layout = LayoutModel.shared
    @State private var sub: [String: String] = [:]
    @State private var allBackups = false

    init(m: StudioModel) { self.m = m; self.preview = m.preview }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            UpdateBanner(m: m)
            HStack(spacing: 0) {
                previewPane
                Rectangle().fill(Theme.border).frame(width: 1)
                sidebar.frame(width: 380)
            }
            footer
        }
        // The hosting view takes the window's minimum from the content, over NSWindow.minSize.
        .frame(minWidth: 960)
        .background(Theme.canvas)
        .preferredColorScheme(.dark)
    }

    var topBar: some View {
        HStack(spacing: 14) {
            // Header keeps the green logo; the serpent-ring icon is for app icons only.
            Image(systemName: "camera.aperture").font(.system(size: 18, weight: .bold)).foregroundStyle(Theme.neon)
                .shadow(color: Theme.neon.opacity(0.6), radius: 6)
            Text("KIYO STUDIO").font(.system(size: 14, weight: .black)).tracking(3).foregroundStyle(Theme.text)
            statusPill(m.extStatus.uppercased(), active: m.extReady)
            GamerChip()
            Spacer()
            if m.needsRestart {
                Text("RESTART TO FINISH THE UPDATE").font(.system(size: 10, weight: .black)).foregroundStyle(.yellow)
                Button("RESTART MAC…") { m.askRestart() }.buttonStyle(OutlineButtonStyle(color: .yellow))
            }
            // Narrow window: CHECK FOR UPDATES leaves the header first (it stays on the APP tab),
            // then the camera buttons shorten to INSTALL / REMOVE. Same order as Kiyo Studio WIN.
            ViewThatFits(in: .horizontal) {
                headerButtons(check: true, long: true)
                headerButtons(check: false, long: true)
                headerButtons(check: false, long: false)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(Theme.surface)
        .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .bottom)
    }

    func headerButtons(check: Bool, long: Bool) -> some View {
        HStack(spacing: 14) {
            if check {
                Button("CHECK FOR UPDATES") { m.checkUpdate() }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
                    .help("Look on GitHub for a newer Kiyo Studio (same as the button on the APP tab)")
            }
            if layout.editing {
                Button("RESET") { layout.resetLayout() }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
                    .help("Put the tabs, names and pins back to how the app shipped")
                Button("DONE") { layout.editing = false }.buttonStyle(OutlineButtonStyle())
            } else {
                Button("ARRANGE") { layout.editing = true }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
                    .help("Drag tabs to reorder, rename them, and right-click any tab or switch to pin it")
            }
            if m.cameraInstalled {
                Button(long ? "REMOVE CAMERA" : "REMOVE") { m.onRemove() }.buttonStyle(OutlineButtonStyle(color: Theme.danger))
                    .help("Remove the Kiyo Pro virtual camera; the app and your settings stay")
            } else {
                Button(long ? "INSTALL CAMERA" : "INSTALL") { m.onInstall() }.buttonStyle(OutlineButtonStyle())
                    .help("Install the Kiyo Pro virtual camera")
            }
            Button("UNINSTALL ALL") { m.onUninstall() }.buttonStyle(OutlineButtonStyle(color: Theme.danger))
                .help("Remove the camera, every setting, profile, picture and log, and move the app to the Trash")
        }.fixedSize()
    }

    var previewPane: some View {
        ZStack {
            GridTexture()
            // The picture and its badges share one 16:9 box, so the badges always sit inside the video.
            ZStack {
            if preview.running {
                PreviewView(session: preview.session)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "video.slash").font(.system(size: 34)).foregroundStyle(Theme.secondary)
                    Text(m.extReady ? "Starting the Kiyo Pro picture…" : "Install the Kiyo Pro camera to see the picture")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
            }
            if m.coach.on { CoachOverlay(c: m.coach) }
            VStack {
                HStack(spacing: 8) {
                    if preview.running { liveTag }
                    hudLabel(preview.running ? preview.deviceName.uppercased() : "NO SIGNAL")
                    Spacer()
                    if preview.running, !preview.resolution.isEmpty { hudLabel(preview.resolution) }
                    if let fps = m.live["fps"] as? Double { hudLabel(String(format: "%.0f FPS", fps)) }
                    if m.usbSlow { hudLabel("USB 2 LINK: USE A USB 3 PORT FOR 60 FPS").help("Plugged in at \(m.usb). A USB 3 port gives the camera room for full speed.") }
                    if let faces = m.live["faces"] as? Int { hudLabel("\(faces) FACE\(faces == 1 ? "" : "S")") }
                    if let g = m.live["gesture"] as? String, !g.isEmpty { effectChip("GESTURE: \(g.uppercased())") }
                    if (m.live["crying"] as? Bool) == true { effectChip("POUT 😢") }
                }
                PinStrip(layout: layout, isOn: pinOn, activate: pinActivate)
                Spacer()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(m.activeEffects) { a in
                            ActiveChip(label: a.label, open: { m.tab = a.tab }, close: { a.off(&m.fx) })
                        }
                    }
                }
            }
            .padding(10)
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: pinned features (right-click "Pin to screen" → quick-access strip)

    /// Is this pinned feature currently on / selected?
    /// Split a "sub:<tab>:<area>" pin id into (tab, area). Tab and area ids carry no colon.
    private func subParts(_ id: String) -> (String, String)? {
        guard id.hasPrefix("sub:") else { return nil }
        let p = id.dropFirst(4).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard p.count == 2 else { return nil }
        return (String(p[0]), String(p[1]))
    }

    /// The area id shown for a tab when nothing is picked yet (its first default area).
    private func firstSub(_ tab: String) -> String {
        switch tab {
        case "CAMERA": return Self.cameraSubs.first ?? ""
        case "EFFECTS": return Self.effectsSubs.first ?? ""
        case "STYLE": return Self.styleSubs.first ?? ""
        default: return ""
        }
    }

    func pinOn(_ pin: Pin) -> Bool {
        if pin.id.hasPrefix("tab:") { return m.tab == String(pin.id.dropFirst(4)) }
        if let (tab, area) = subParts(pin.id) { return m.tab == tab && (sub[tab] ?? firstSub(tab)) == area }
        return m.switchOn(pin.id) ?? false
    }

    /// Run a pinned feature: jump to its tab, or flip its switch.
    func pinActivate(_ pin: Pin) {
        if pin.id.hasPrefix("tab:") { m.tab = String(pin.id.dropFirst(4)); return }
        if let (tab, area) = subParts(pin.id) { m.tab = tab; sub[tab] = area; return }
        m.flipSwitch(pin.id)
    }

    var sidebar: some View {
        VStack(spacing: 0) {
            ArrangeableTabBar(layout: layout, selection: $m.tab)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch m.tab {
                    case "EFFECTS": effectsTab
                    case "STYLE", "FUN", "LOOKS": styleTab
                    case "COACH": CoachTab(m: m, c: m.coach)
                    case "CHECK": CheckTab(m: m, c: m.check)
                    case "APP": appTab
                    default: cameraTab
                    }
                }
                .padding(16)
            }
            profileBar
        }
        .background(Theme.surface)
    }

    // Sub-tab picked inside each main tab (swap left and right instead of scrolling down).
    func subBinding(_ tab: String, _ first: String) -> Binding<String> {
        Binding(get: { sub[tab] ?? first }, set: { sub[tab] = $0 })
    }

    // CAMERA: the camera itself. One screen: camera list (feed, controls, device info) with TEST and COMPARE under it; capabilities; stealth.
    static let cameraSubs = ["CAMERAS", "CAPABILITIES", "STEALTH"]
    @ViewBuilder var cameraTab: some View {
        let s = subBinding("CAMERA", "CAMERAS")
        ArrangeableSubTabBar(layout: layout, tab: "CAMERA", defaults: Self.cameraSubs, selection: s)
        switch s.wrappedValue {
        case "CAPABILITIES":
        SectionHeader(title: "Capabilities", trailing: m.capsCamera)
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("QUALITY").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Theme.secondary)
                    Spacer()
                    Picker("", selection: $m.fx.quality) {
                        Text("Fast · 720p").tag("fast"); Text("Best · 1080p").tag("best")
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 220)
                    .disabled(!m.caps.contains { $0.id == "quality" && $0.present })
                }
                ForEach(m.caps.filter(\.present)) { c in
                    HStack(alignment: .top) {
                        Text(c.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                        Spacer()
                        Text(c.detail).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.neon)
                            .multilineTextAlignment(.trailing)
                    }
                }
                let missing = m.caps.filter { !$0.present }.map(\.name)
                if !missing.isEmpty {
                    Text("Unavailable on this camera: " + missing.joined(separator: ", ") + ". Ring light: on/off and level on its dial.")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }
                if m.caps.isEmpty { Text("Plug in the camera to scan it.").font(.system(size: 10)).foregroundStyle(Theme.secondary) }
            }
        }
        case "STEALTH": StealthPanel(m: m)
        default: SourcePanel(m: m, section: "ALL")  // camera list, TEST and COMPARE on one screen
        }
    }

    // EFFECTS: the Razer Kiyo's own controls, presets, and on-screen effects, one sub-tab each.
    static let effectsSubs = ["RAZER KIYO", "PRESETS", "SCREEN"]
    @ViewBuilder var effectsTab: some View {
        let s = subBinding("EFFECTS", "RAZER KIYO")
        ArrangeableSubTabBar(layout: layout, tab: "EFFECTS", defaults: Self.effectsSubs, selection: s)
        switch s.wrappedValue {
        case "PRESETS":
            if m.hw.isEmpty { Card { Text("Plug in a Razer Kiyo to use zoom and focus presets.").font(.system(size: 11)).foregroundStyle(Theme.secondary) } }
            else {
            SectionHeader(title: "Zoom presets")
            HStack {
                ForEach([100, 110, 120, 140], id: \.self) { z in
                    Button("\(Double(z) / 100, specifier: "%.1f")×") { m.setHW("zoom-abs", z) }
                        .buttonStyle(OutlineButtonStyle(color: m.hw["zoom-abs"]?.value == z ? Theme.neon : Theme.secondary))
                }
            }
            HStack {
                Button("STRAIGHT LENS (197)") { m.setHW("focus-abs", 197) }.buttonStyle(OutlineButtonStyle())
                Button("REFRESH") { m.refreshHardware() }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
            }
            SectionHeader(title: "Screen Focus Memory")
            HStack {
                Button("SAVE SCREEN FOCUS") { m.screenFocus(save: true) }.buttonStyle(OutlineButtonStyle())
                Button("LOAD SCREEN FOCUS") { m.screenFocus(save: false) }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
            }
            Text("Focus on the screen by hand (auto focus off), then SAVE. LOAD brings it back in about 3 s.")
                .font(.system(size: 10)).foregroundStyle(Theme.secondary)
            }
        SectionHeader(title: "Picture")
        Card {
            VStack(spacing: 12) {
                NeonSlider(title: "Exposure", value: $m.fx.exposure, range: -1...1, displayValue: String(format: "%+.2f EV", m.fx.exposure))
                NeonSlider(title: "Brightness", value: $m.fx.brightness, range: -0.3...0.3, displayValue: String(format: "%+.2f", m.fx.brightness))
                NeonSlider(title: "Contrast", value: $m.fx.contrast, range: 0.6...1.6, displayValue: String(format: "%.2f", m.fx.contrast))
                NeonSlider(title: "Saturation", value: $m.fx.saturation, range: 0...2, displayValue: String(format: "%.2f", m.fx.saturation))
                NeonSlider(title: "Vibrance", value: $m.fx.vibrance, range: -1...1, displayValue: String(format: "%+.2f", m.fx.vibrance))
                NeonSlider(title: "Warmth", value: $m.fx.warmth, range: -1...1, displayValue: String(format: "%+.2f", m.fx.warmth))
                NeonSlider(title: "Tint", value: $m.fx.tint, range: -1...1, displayValue: String(format: "%+.2f", m.fx.tint))
                NeonSlider(title: "Sharpen", value: $m.fx.sharpen, range: 0...2, displayValue: String(format: "%.2f", m.fx.sharpen))
                ToggleRow(title: "Mirror", isOn: $m.fx.mirror, pin: "sw:MIRROR", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right")
            }
        }
        SectionHeader(title: "Color LUT")
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text(m.fx.lut.isEmpty ? "Import a .cube 3D LUT (Resolve, Lightroom, film looks) to grade the whole picture." : "In use: \(m.fx.lut.split(separator: "?").first ?? "")")
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                HStack(spacing: 8) {
                    Button("IMPORT .CUBE LUT…") { m.chooseLUT() }.buttonStyle(OutlineButtonStyle())
                    if !m.fx.lut.isEmpty {
                        Button("REMOVE") { m.clearLUT() }.buttonStyle(OutlineButtonStyle())
                    }
                }
            }
        }
        case "SCREEN":
        SectionHeader(title: "Lighting")
        ChipPicker(items: FXSettings.lights, selection: $m.fx.light)
        SectionHeader(title: "Framing and eyes")
        Card {
            VStack(spacing: 12) {
                ToggleRow(title: "Follow me", subtitle: "Keeps the main person centred and close", isOn: $m.fx.frame, pin: "sw:FOLLOW ME", icon: "person.crop.square.badge.camera")
                if m.fx.frame {
                    NeonSlider(title: "Close-up", value: $m.fx.frameZoom, range: 1...2.5, displayValue: String(format: "%.1f×", m.fx.frameZoom))
                }
                ToggleRow(title: "Eye contact (beta)", subtitle: "Looks into the lens while you read the screen", isOn: $m.fx.eyes, pin: "sw:EYE CONTACT", icon: "eye")
                if m.fx.eyes { NeonSlider(title: "Strength", value: $m.fx.eyeStrength, range: 0...1, displayValue: String(format: "%.0f%%", m.fx.eyeStrength * 100)) }
            }
        }
        SectionHeader(title: "Background")
        HStack(spacing: 8) {
            ForEach([("none", "person.crop.rectangle"), ("blur", "drop.halffull"),
                     ("fixed", "photo"), ("dynamic", "sparkles"), ("custom", "square.and.arrow.down")], id: \.0) { b in
                Button {
                    m.fx.bg = b.0
                    if b.0 == "fixed", !FXSettings.fixedScenes.contains(m.fx.scene) { m.fx.scene = "studio" }
                    if b.0 == "dynamic", !FXSettings.dynamicScenes.contains(m.fx.scene) { m.fx.scene = "aurora" }
                } label: {
                    Card(active: m.fx.bg == b.0) {
                        VStack(spacing: 6) {
                            Image(systemName: b.1).font(.system(size: 16))
                            Text(b.0.uppercased()).font(.system(size: 9, weight: .bold)).tracking(0.8)
                        }
                        .foregroundStyle(m.fx.bg == b.0 ? Theme.neon : Theme.secondary)
                        .frame(maxWidth: .infinity)
                    }
                }.buttonStyle(.plain)
                .pinMenu(b.0 == "blur" ? "sw:BLUR" : "bg:\(b.0)", b.0 == "blur" ? "BLUR" : "\(b.0.uppercased()) BG", b.1)
            }
        }
        if m.fx.bg == "blur" {
            Card { NeonSlider(title: "Blur", value: $m.fx.blur, range: 4...40, unit: "") }
        }
        if m.fx.bg == "fixed" { ChipPicker(items: FXSettings.fixedScenes, selection: $m.fx.scene) }
        if m.fx.bg == "dynamic" { ChipPicker(items: FXSettings.dynamicScenes, selection: $m.fx.scene) }
        if m.fx.bg == "custom" {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text(m.fx.media.isEmpty ? "Your own picture or video (videos loop)." : "In use: \(m.fx.media.split(separator: "?").first ?? "")")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    Button("CHOOSE PICTURE OR VIDEO…") { m.chooseMedia() }.buttonStyle(OutlineButtonStyle())
                    HStack(spacing: 6) {
                        TextField("Paste a link to a picture or video", text: $m.mediaLink)
                            .textFieldStyle(.roundedBorder).font(.system(size: 11))
                        Button(m.mediaBusy ? "…" : "USE LINK") { m.downloadMedia() }.buttonStyle(OutlineButtonStyle()).disabled(m.mediaBusy)
                    }
                    Text("Free galleries: click a picture to use it.")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    GalleryView(g: m.gallery, busy: m.mediaBusy) { item, credit in m.useGallery(item, credit: credit) }
                    Button("MORE FREE PHOTOS ON UNSPLASH") {
                        if let u = URL(string: "https://unsplash.com/s/photos/virtual-background") { NSWorkspace.shared.open(u) }
                    }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
                }
            }
        }
        default:
            SectionHeader(title: "Ring light", trailing: "DIAL")
            Card {
                Text("Turn the dial on the ring to set its level; click it fully back to switch the ring off. The camera has no USB control for the ring, so the app never turns the camera off to dim it. Camera on/off stays its own switch.")
                    .font(.system(size: 10)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            SectionHeader(title: m.hwCamera, trailing: "FW \(m.firmware)")
        if m.hw.isEmpty {
            Card { Text("Plug in a Razer Kiyo. kiyoctl talks to it directly, even while other apps use it.")
                .font(.system(size: 11)).foregroundStyle(Theme.secondary) }
        }
            if !m.hw.isEmpty {
            Card {
                VStack(spacing: 12) {
                    ToggleRow(title: "Auto focus", isOn: Binding(get: { m.hwAuto("auto-focus") },
                                                                 set: { m.setHW("auto-focus", $0 ? 1 : 0) }))
                    ToggleRow(title: "Auto white balance", isOn: Binding(get: { m.hwAuto("auto-white-balance-temp") },
                                                                         set: { m.setHW("auto-white-balance-temp", $0 ? 1 : 0) }))
                    ToggleRow(title: "Auto exposure", isOn: Binding(get: { (m.hw["auto-exposure-mode"]?.value ?? 1) != 1 },
                                                                    set: { m.setHW("auto-exposure-mode", $0 ? 8 : 1) }))
                    ToggleRow(title: "Backlight compensation", isOn: Binding(get: { m.hwAuto("backlight-compensation") },
                                                                             set: { m.setHW("backlight-compensation", $0 ? 1 : 0) }))
                    HStack(spacing: 8) {
                        Button("LOCK EXPOSURE") { m.lockAuto(wb: false) }.buttonStyle(OutlineButtonStyle())
                            .help("Meter once, then hold: stops the picture pumping (kiyoctl autoexpose)")
                        Button("LOCK WHITE BALANCE") { m.lockAuto(wb: true) }.buttonStyle(OutlineButtonStyle())
                            .help("Meter the colour once, then hold it (kiyoctl autowb)")
                        Spacer()
                    }
                }
            }
            Card {
                VStack(spacing: 14) {
                    ForEach(hwControls, id: \.key) { c in
                        if let ctl = m.hw[c.key], let lo = ctl.min, let hi = ctl.max, hi > lo {
                            NeonSlider(title: c.label, value: m.hwBinding(c.key), range: Double(lo)...Double(hi),
                                       displayValue: "\(ctl.value)")
                        }
                    }
                }
            }
            }
        }
    }

    // STYLE: detection on top, then masks, gestures and analysis as sub-tabs.
    static let styleSubs = ["MASKS", "FRAMES", "GESTURES", "ANALYSIS"]
    @ViewBuilder var styleTab: some View {
        let s = subBinding("STYLE", "MASKS")
        Card { ToggleRow(title: "Detection", subtitle: "Shows the face box and gesture name on the picture", isOn: $m.fx.debug, pin: "sw:DETECTION", icon: "viewfinder") }
        ArrangeableSubTabBar(layout: layout, tab: "STYLE", defaults: Self.styleSubs, selection: s)
        switch s.wrappedValue {
        case "FRAMES": framesSection
        case "GESTURES":
            nudgeSection
            gesturesSection
        case "ANALYSIS": analysisSection
        default:
            masksSection
            charactersSection
            tryOnSection
        }
    }

    @ViewBuilder var charactersSection: some View {
        SectionHeader(title: "Characters", trailing: "follows mouth, eyes, brows")
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(Array(zip(FXSettings.characters, ["🚫", "🪄", "🦸", "🤖", "🦊", "🔧", "🪲"])), id: \.0) { c in
                Button { m.fx.character = c.0 } label: {
                    Card(active: m.fx.character == c.0) {
                        VStack(spacing: 4) {
                            Text(c.1).font(.system(size: 22))
                            Text(c.0 == "techsuit" ? "TECH SUIT" : c.0 == "bughero" ? "BUG HERO" : c.0.uppercased())
                                .font(.system(size: 9, weight: .bold)).tracking(0.8)
                                .foregroundStyle(m.fx.character == c.0 ? Theme.neon : Theme.secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }.buttonStyle(.plain)
                .accessibilityLabel(c.0 == "none" ? "No character" : "Character \(c.0)")
                .accessibilityAddTraits(m.fx.character == c.0 ? .isSelected : [])
            }
        }
    }

    @ViewBuilder var tryOnSection: some View {
        SectionHeader(title: "Try-on")
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("SKIN TONE").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Theme.secondary)
                ChipPicker(items: FXSettings.tones, selection: $m.fx.tone)
                Text("HAIRCUT").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Theme.secondary)
                ChipPicker(items: FXSettings.hairs, selection: $m.fx.hair)
                if m.fx.hair != "none" {
                    Text("HAIR COLOUR").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Theme.secondary)
                    ChipPicker(items: FXSettings.hairColors, selection: $m.fx.hairColor)
                }
                Text("CLOTHES").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Theme.secondary)
                ChipPicker(items: FXSettings.outfits, selection: $m.fx.outfit)
            }
        }
    }

    // FRAMES: an overlay drawn around the picture.
    @ViewBuilder var framesSection: some View {
        SectionHeader(title: "Frames", trailing: "drawn over the picture")
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(Array(zip(FXSettings.overlays, ["🚫", "💚", "🎞️", "🖼️", "🏆", "💖"])), id: \.0) { o in
                Button { m.fx.overlay = o.0 } label: {
                    Card(active: m.fx.overlay == o.0) {
                        VStack(spacing: 4) {
                            Text(o.1).font(.system(size: 22))
                            Text(o.0.uppercased()).font(.system(size: 9, weight: .bold)).tracking(0.8)
                                .foregroundStyle(m.fx.overlay == o.0 ? Theme.neon : Theme.secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }.buttonStyle(.plain)
                .accessibilityLabel(o.0 == "none" ? "No frame" : "Frame \(o.0)")
                .accessibilityAddTraits(m.fx.overlay == o.0 ? .isSelected : [])
            }
        }
    }

    // Nudge: shakes the picture for a moment and plays Kiyo Studio's own buzz on this Mac.
    @ViewBuilder var nudgeSection: some View {
        SectionHeader(title: "Nudge")
        Card {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("SHAKE THE PICTURE").font(.system(size: 11, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.text)
                    Text("Everyone in the call sees it shake; the buzz plays on this Mac")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button("NUDGE") { m.fx.nudgeAt = Date().timeIntervalSince1970; NudgeSound.play() }
                    .buttonStyle(OutlineButtonStyle())
                    .accessibilityHint("Shakes the Kiyo Pro picture and plays a short buzz")
            }
        }
    }

    // ANALYSIS: skin view (cosmetic, not medical).
    @ViewBuilder var analysisSection: some View {
        SectionHeader(title: "Skin view", trailing: "cosmetic")
        Card {
            VStack(alignment: .leading, spacing: 8) {
                ChipPicker(items: FXSettings.skinViews, selection: $m.fx.skinView)
                Text("Texture lights up fine detail. Even previews a soft-focus finish.")
                    .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                ToggleRow(title: "Skin metrics", subtitle: "Cosmetic estimates from the picture; light and focus change them",
                          isOn: $m.fx.skinMetrics, pin: "sw:SKIN METRICS", icon: "chart.bar")
                if m.fx.skinMetrics {
                    let sk = m.live["skin"] as? [String: Double] ?? [:]
                    if sk.isEmpty {
                        Text("Face the camera in even light…").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    } else {
                        metricRow("LOOK AGE", sk["age"], unit: " yrs", max: 80)
                        metricRow("TEXTURE", sk["texture"])
                        metricRow("FINE LINES", sk["wrinkles"])
                        metricRow("RED SPOTS", sk["acne"])
                        Text("Higher = more visible. A rough guess for fun, not a measurement and not a diagnosis.")
                            .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    }
                }
                Label("Not medical advice. See a dermatologist about any spot that changes in size, shape or colour.",
                      systemImage: "cross.case")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
            }
        }
    }

    func metricRow(_ name: String, _ v: Double?, unit: String = "", max top: Double = 100) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Theme.secondary)
                .frame(width: 80, alignment: .leading)
            ProgressView(value: min(top, v ?? 0), total: top).tint(Theme.neon)
            Text(v.map { "\(Int($0.rounded()))\(unit)" } ?? "–").font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.text).frame(width: 56, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    // Face masks that follow the face.
    @ViewBuilder var masksSection: some View {
        SectionHeader(title: "Pets", trailing: "follow your face")
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(Array(zip(FXSettings.skins, ["🚫", "🐶", "🐱", "🐰", "🕶️", "👑"])), id: \.0) { s in
                Button { m.fx.skin = s.0 } label: {
                    Card(active: m.fx.skin == s.0) {
                        VStack(spacing: 4) {
                            Text(s.1).font(.system(size: 22))
                            Text(s.0.uppercased()).font(.system(size: 9, weight: .bold)).tracking(0.8)
                                .foregroundStyle(m.fx.skin == s.0 ? Theme.neon : Theme.secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }.buttonStyle(.plain)
            }
        }
    }

    // Gesture reactions and the detection overlay.
    @ViewBuilder var gesturesSection: some View {
        SectionHeader(title: "Gestures")
        Card {
            VStack(spacing: 10) {
                ToggleRow(title: "🫶 Heart hands", subtitle: "Sends floating hearts", isOn: $m.fx.hearts, pin: "sw:HEART HANDS", icon: "heart")
                ToggleRow(title: "👍 Thumbs up", subtitle: "Thumbs burst", isOn: $m.fx.thumbs, pin: "sw:THUMBS UP", icon: "hand.thumbsup")
                ToggleRow(title: "✌️ Peace", subtitle: "Peace signs and sparkles", isOn: $m.fx.peace, pin: "sw:PEACE", icon: "hand.raised")
                ToggleRow(title: "🤘 Rock on", subtitle: "Flames", isOn: $m.fx.rock, pin: "sw:ROCK ON", icon: "flame")
                ToggleRow(title: "🥺 Pout", subtitle: "A crying pout draws tears", isOn: $m.fx.tears, pin: "sw:POUT", icon: "drop")
                ToggleRow(title: "👋 Wave", subtitle: "Swing an open hand side to side", isOn: $m.fx.wave, pin: "sw:WAVE", icon: "hand.wave")
                ToggleRow(title: "👏 Clap", subtitle: "Bring both hands together", isOn: $m.fx.clap, pin: "sw:CLAP", icon: "hands.clap")
                ToggleRow(title: "🎉 Confetti", subtitle: "Raise both open hands above your head", isOn: $m.fx.confetti, pin: "sw:CONFETTI", icon: "party.popper")
            }
        }
    }

    // APP: login, updates, cameras, about.
    @ViewBuilder var appTab: some View {
        SectionHeader(title: "Use in calls", trailing: "Zoom, Meet, Teams, browsers")
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Every effect here goes out through the Kiyo Pro camera. In your call app or website, pick the camera named Kiyo Pro. Razer Kiyo is the plain picture, without effects. Each app remembers its own pick, so choose Kiyo Pro once per app (in Chrome, Settings > Privacy > Camera sets it for every site).")
                    .font(.system(size: 11)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("TEST IN BROWSER") {
                        if let u = URL(string: "https://webcamtests.com/") { NSWorkspace.shared.open(u) }
                    }.buttonStyle(OutlineButtonStyle())
                    .help("Opens webcamtests.com: choose Kiyo Pro in its camera list")
                    Spacer()
                }
            }
        }
        SectionHeader(title: "App")
        Card {
            VStack(spacing: 10) {
                ToggleRow(title: "Launch at login", subtitle: "Starts in the menu bar and re-applies your profile",
                          isOn: Binding(get: { m.launchAtLogin }, set: { m.toggleLogin($0) }))
                ToggleRow(title: "Show icon in menu bar", subtitle: "Off: open Kiyo Studio from the Dock or Applications",
                          isOn: Binding(get: { m.showMenuBarIcon }, set: { m.toggleMenuBarIcon($0) }))
                UpdateToggle(m: m)
                HStack {
                    Button("CHECK FOR UPDATES") { m.checkUpdate() }.buttonStyle(OutlineButtonStyle())
                    Button("OPEN BACKUPS") { m.openBackups() }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
                    Spacer()
                }
            }
        }
        SectionHeader(title: "Backups", trailing: "last \(m.backupList.count)")
        Card {
            VStack(alignment: .leading, spacing: 6) {
                if m.backupList.isEmpty {
                    Text("Every SAVE keeps the old version here (newest 20).").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }
                ForEach(allBackups ? m.backupList : Array(m.backupList.prefix(3)), id: \.self) { b in
                    HStack {
                        Text(b.profile).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                        Text(b.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.secondary)
                        Spacer()
                        Button("RESTORE") { m.restoreBackup(b) }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
                            .help("Puts this version back as \(b.profile) and applies it (the current one is backed up first)")
                    }
                }
                if m.backupList.count > 3 {
                    Button(allBackups ? "SHOW LAST 3" : "SHOW \(m.backupList.count - 3) OLDER") { allBackups.toggle() }
                        .buttonStyle(OutlineButtonStyle(color: Theme.secondary))
                }
            }
        }.onAppear { m.loadBackups() }
        SectionHeader(title: "Gamer")
        Card { GamerCard() }
        SectionHeader(title: "Installed parts")
        Card { PartsPanel(m: m) }
        SectionHeader(title: "Version")
        Card { VersionPanel(m: m) }
    }

    var profileBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(m.profiles, id: \.self) { p in Button(p) { m.switchProfile(p) } }
                    Divider()
                    Button("New profile…") { m.newProfile() }
                } label: { Text("PROFILE: \(m.profile.uppercased())").font(.system(size: 10, weight: .bold)) }
                    .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                if m.fx != m.saved { Text("UNSAVED").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Theme.danger) }
            }
            HStack(spacing: 8) {
                Button("SAVE") { m.save() }.buttonStyle(OutlineButtonStyle())
                Button("REVERT") { m.revert() }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
                Button("RESET") { m.reset() }.buttonStyle(OutlineButtonStyle(color: Theme.danger))
                Spacer()
            }
        }
        .padding(14)
        .background(Theme.raised)
        .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .top)
    }

    var footer: some View {
        HStack {
            Text(m.message).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.neon)
            Spacer()
            Text("Unofficial. Not affiliated with or endorsed by Razer Inc.")
                .font(.system(size: 9)).foregroundStyle(Theme.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .background(Theme.surface)
        .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .top)
    }
}

/// COACH: the screen coach for BIOS, firmware and OS updates.
struct CoachTab: View {
    @ObservedObject var m: StudioModel
    @ObservedObject var c: ScreenCoach

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "Screen coach")
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    ToggleRow(title: "Coach", subtitle: "Point the Kiyo at the screen you are updating", isOn: Binding(
                        get: { c.on }, set: { $0 ? m.startCoach() : m.stopCoach() }), pin: "sw:SCREEN COACH", icon: "graduationcap")
                    ToggleRow(title: "Talk", subtitle: "Says each step out loud", isOn: $c.voice, pin: "sw:TALK", icon: "speaker.wave.2")
                    Text("On-device AI reads the screen, says the next step and points at the key. It never presses keys or runs the update: you do every step.")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }
            }
            // START / REPEAT, the same two buttons Windows Studio shows, always in view.
            HStack(spacing: 8) {
                Button(c.on ? "STOP" : "START") { c.on ? m.stopCoach() : m.startCoach() }
                    .buttonStyle(OutlineButtonStyle()).help(c.on ? "Stop the screen coach" : "Start the screen coach")
                Button("REPEAT") { c.repeatStep() }
                    .buttonStyle(OutlineButtonStyle()).disabled(!c.on).opacity(c.on ? 1 : 0.4)
                    .help("Say the current step again")
            }
            SectionHeader(title: "What are you doing?")
            ChipPicker(items: Procedures.all.map(\.id), selection: $c.procedure)
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(c.steps.enumerated()), id: \.offset) { i, s in
                        HStack(spacing: 8) {
                            Image(systemName: i < c.stepIndex ? "checkmark.circle.fill" : i == c.stepIndex ? "play.circle.fill" : "circle")
                                .foregroundStyle(i <= c.stepIndex ? Theme.neon : Theme.secondary)
                            Text("\(i + 1). \(s.title)").font(.system(size: 11, weight: i == c.stepIndex ? .bold : .regular))
                                .foregroundStyle(i == c.stepIndex ? Theme.text : Theme.secondary)
                            Spacer()
                            if i == c.stepIndex { Text(s.key).font(.system(size: 10, weight: .black, design: .monospaced)).foregroundStyle(.yellow) }
                        }
                    }
                }
            }
            if c.on {
                SectionHeader(title: "Seen on screen")
                Card {
                    VStack(alignment: .leading, spacing: 3) {
                        if !c.keys.isEmpty { Text("Keys: " + c.keys.joined(separator: "  ")).font(.system(size: 10, weight: .bold)).foregroundStyle(.yellow) }
                        ForEach(c.seen, id: \.self) { Text($0).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.secondary).lineLimit(1) }
                        if c.seen.isEmpty { Text("No text yet. Fill the picture with the screen and hold still.").font(.system(size: 10)).foregroundStyle(Theme.secondary) }
                    }
                }
                SectionHeader(title: "Log")
                Card {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(c.log, id: \.self) { Text($0).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.secondary) }
                    }
                }
            }
        }
    }
}

struct ActiveFX: Identifiable {
    let label: String
    let tab: String
    let off: (inout FXSettings) -> Void
    var id: String { label }
}

/// A removable effect chip: tap the name to open its settings, tap X to turn it off.
struct ActiveChip: View {
    let label: String
    let open: () -> Void
    let close: () -> Void
    var body: some View {
        HStack(spacing: 7) {
            Button(action: open) {
                Text(label).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Theme.neon)
            }.buttonStyle(.plain).help("Open \(label.lowercased()) settings")
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.neon)
                    .frame(width: 14, height: 14).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Turn off \(label.lowercased())")
        }
        .padding(.leading, 9).padding(.trailing, 5).padding(.vertical, 4)
        .background(Theme.canvas.opacity(0.8))
        .overlay(ChamferedRect(cut: 4).stroke(Theme.neon.opacity(0.6)))
    }
}

/// Which version runs, which is newest, what changes, and how far an install has got.
struct VersionPanel: View {
    @ObservedObject var m: StudioModel
    var cameraBuild: String? { m.live["build"] as? String }
    var newer: Bool { !m.latest.isEmpty && m.latest.compare(m.appVersion, options: .numeric) == .orderedDescending }

    func row(_ k: String, _ v: String, _ good: Bool = true) -> some View {
        HStack {
            Text(k).font(.system(size: 10)).foregroundStyle(Theme.secondary)
            Spacer()
            Text(v).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(good ? Theme.neon : Theme.text)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            row("This app", "\(m.appVersion) (build \(m.appBuild))")
            row("Kiyo Pro camera running",
                cameraBuild.map { "build \($0)" } ?? (m.needsRestart ? "restart needed" : m.extReady ? "running" : "not running"),
                cameraBuild == m.appBuild)
            if cameraBuild != nil && cameraBuild != m.appBuild {
                Text("The camera still runs an older build. Click INSTALL, then restart if asked.")
                    .font(.system(size: 10)).foregroundStyle(Theme.text)
            }
            row("Newest on GitHub", m.latest.isEmpty ? "click CHECK FOR UPDATES" : "\(m.latest)\(newer ? " (new)" : "")", !newer)
            if newer && !m.latestNotes.isEmpty {
                Text("COMING IN \(m.latest)").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Theme.neon)
                ForEach(m.latestNotes, id: \.self) { Text("• " + $0).font(.system(size: 10)).foregroundStyle(Theme.text) }
            }
            Text("IN THIS VERSION").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Theme.secondary)
                .padding(.top, 3)
            ForEach(StudioModel.whatsNew, id: \.self) { Text("• " + $0).font(.system(size: 10)).foregroundStyle(Theme.text) }
            if m.installStage > 0 || m.needsRestart {
                Text("INSTALL PROGRESS").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Theme.secondary)
                    .padding(.top, 3)
                let steps = ["Asked macOS", "Your OK", "Installed", m.needsRestart ? "Restart Mac" : "Running"]
                HStack(spacing: 4) {
                    ForEach(steps.indices, id: \.self) { i in
                        let done = m.installStage > i + 1 || (i == 3 && m.installStage == 4)
                        let now = !done && (m.installStage == i + 1 || (i == 3 && m.needsRestart))
                        Text((done ? "✓ " : now ? "● " : "○ ") + steps[i])
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(done ? Theme.neon : now ? Theme.text : Theme.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .overlay(ChamferedRect(cut: 3).stroke(done ? Theme.neon.opacity(0.6) : Theme.border))
                    }
                }
            }
        }
    }
}

// Kiyo Studio's own nudge buzz: a short wobbling two-tone chirp, made from scratch here (no recorded sound).
enum NudgeSound {
    private static let data: Data = {
        let rate = 44_100, n = Int(Double(rate) * 0.55)
        var pcm = Data(capacity: n * 2)
        var phase = 0.0
        for i in 0..<n {
            let t = Double(i) / Double(rate)
            let part = t < 0.22 ? 0 : 1
            let local = part == 0 ? t : t - 0.26
            let base = part == 0 ? 660.0 : 880.0
            let f = base * (1 - 0.35 * min(1, local / 0.22)) * (1 + 0.04 * sin(2 * .pi * 28 * t))
            phase += 2 * .pi * f / Double(rate)
            let env = local < 0 ? 0 : min(1, local / 0.01) * max(0, 1 - local / (part == 0 ? 0.22 : 0.29))
            let v = (sin(phase) * 0.7 + sin(phase * 2) * 0.2) * env * 0.5
            var sample = Int16(max(-1, min(1, v)) * Double(Int16.max)).littleEndian
            withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
        }
        func u32(_ v: Int) -> Data { var x = UInt32(v).littleEndian; return Data(bytes: &x, count: 4) }
        func u16(_ v: Int) -> Data { var x = UInt16(v).littleEndian; return Data(bytes: &x, count: 2) }
        var d = Data("RIFF".utf8); d += u32(36 + pcm.count); d += Data("WAVEfmt ".utf8)
        d += u32(16); d += u16(1); d += u16(1); d += u32(rate); d += u32(rate * 2); d += u16(2); d += u16(16)
        d += Data("data".utf8); d += u32(pcm.count); d += pcm
        return d
    }()
    private static var current: NSSound?
    static func play() { current?.stop(); current = NSSound(data: data); current?.play() }
}
