// Kiyo Studio: installs the "Kiyo Pro" camera, then controls the Razer Kiyo and the AI effects.
// `Kiyo Studio install` / `remove` on the command line do the install without the window.
import AppKit
import AVFoundation
import SwiftUI
import SystemExtensions

let extensionID = "io.github.kiyoctl.KiyoDriver.Camera"

final class Controller: NSObject, NSApplicationDelegate, OSSystemExtensionRequestDelegate {
    var window: NSWindow!
    var model: StudioModel!
    var statusItem: NSStatusItem!
    var quitWhenDone = false

    func applicationDidFinishLaunching(_ n: Notification) {
        let args = CommandLine.arguments
        if args.contains("install") || args.contains("remove") {
            quitWhenDone = true
            if args.contains("install") { install() } else { remove() }
            return
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if let i = args.firstIndex(of: "--compare"), i + 1 < args.count {
            // Headless: test every camera for a few seconds and write the numbers as JSON (no frames kept).
            let secs = args.firstIndex(of: "--seconds").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 5
            HeadlessCompare.run(to: args[i + 1], seconds: secs)
            return
        }
        model = StudioModel()
        model.onInstall = { [weak self] in self?.install() }
        model.onRemove = { [weak self] in self?.remove() }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Kiyo Studio"
        window.minSize = NSSize(width: 960, height: 620)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: StudioView(m: model))
        window.center()
        if !args.contains("--background") { showWindow() }
        setupMenuBar()
        autoUpgrade()
    }

    func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Kiyo Studio")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Kiyo Studio", action: #selector(showWindow), keyEquivalent: "o").target = self
        menu.addItem(.separator())
        for (title, sel) in [("Mirror", #selector(toggleMirror)), ("Screen coach", #selector(toggleCoach)),
                             ("Background blur", #selector(toggleBlur)), ("Follow me", #selector(toggleFrame)),
                             ("Eye contact", #selector(toggleEyes)), ("No effects", #selector(clearFX)),
                             ("Straight lens (197)", #selector(straight))] {
            menu.addItem(withTitle: title, action: sel, keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Kiyo Studio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc func showWindow() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    @objc func toggleMirror() { model.fx.mirror.toggle() }
    @objc func toggleCoach() { model.coach.on ? model.stopCoach() : model.startCoach(); model.tab = "COACH"; showWindow() }
    @objc func toggleBlur() { model.fx.bg = model.fx.bg == "blur" ? "none" : "blur" }
    @objc func toggleFrame() { model.fx.frame.toggle() }
    @objc func toggleEyes() { model.fx.eyes.toggle() }
    @objc func clearFX() { let s = model.fx.sharpen; var f = FXSettings(); f.sharpen = s; model.fx = f }
    @objc func straight() { model.setHW("focus-abs", 197) }

    // Closing the window keeps the app in the menu bar, so profiles keep re-applying on plug and wake.
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { quitWhenDone }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return true }

    /// Upgrade: when this app carries a newer camera than the one macOS runs, swap it in by itself.
    var propsRequest: OSSystemExtensionRequest?
    func autoUpgrade() {
        let r = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: extensionID, queue: .main)
        r.delegate = self; propsRequest = r
        OSSystemExtensionManager.shared.submitRequest(r)
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let mine = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        let live = properties.filter { $0.isEnabled && !$0.isUninstalling }
        guard let cur = live.map(\.bundleVersion).max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else { return }
        if mine.compare(cur, options: .numeric) == .orderedDescending {
            say("Updating the Kiyo Pro camera from build \(cur) to \(mine)…")
            install()
        } else {
            verifyLive()
        }
    }

    /// macOS starts a swapped camera extension only at boot. If the Kiyo Pro camera does not show up,
    /// say so plainly and offer the Restart button.
    func verifyLive(tries: Int = 20) {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
            .devices.contains { $0.localizedName == "Kiyo Pro" }
        if found { model?.needsRestart = false; if model?.installStage ?? 0 > 0 { model?.installStage = 4 }; return }
        if tries <= 0 {
            model?.needsRestart = true
            say("The Kiyo Pro camera is updated but macOS starts it only after a restart. Click RESTART MAC when you are ready.")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.verifyLive(tries: tries - 1) }
    }

    @objc func install() {
        say("Asking macOS to install Kiyo Pro…")
        model?.installStage = 1
        // Let go of the camera first: macOS can only swap a camera extension right away when no app holds it.
        if let m = model { if m.coach.on { m.stopCoach() }; m.preview.stop() }
        let r = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: extensionID, queue: .main)
        r.delegate = self; OSSystemExtensionManager.shared.submitRequest(r)
    }

    @objc func remove() {
        say("Asking macOS to remove Kiyo Pro…")
        let r = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: extensionID, queue: .main)
        r.delegate = self; OSSystemExtensionManager.shared.submitRequest(r)
    }

    func say(_ s: String) { model?.message = s; print(s); fflush(stdout) }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        model?.installStage = 2
        say("Waiting for you: System Settings > General > Login Items & Extensions > Camera Extensions, turn on Kiyo Pro.")
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if request === propsRequest { return }
        if result == .completed {
            say("Kiyo Pro camera installed: version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?").")
            model?.installStage = 3
            verifyLive()
        } else {
            say("The new Kiyo Pro camera (version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")) is ready. Restart the Mac to finish (the old one keeps working until then).")
            model?.installStage = 3
            model?.needsRestart = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.model?.preview.start() }
        if quitWhenDone { NSApp.terminate(nil) }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if request === propsRequest { return }
        say("Failed: \(error.localizedDescription)")
        model?.preview.start()
        if quitWhenDone { exit(1) }
    }
}

let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.regular)
app.run()
