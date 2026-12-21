// Kiyo Studio: installs the "Kiyo Pro" camera, then controls the Razer Kiyo and the AI effects.
// `Kiyo Studio install` / `remove` on the command line do the install without the window.
import AppKit
import AVFoundation
import Carbon.HIToolbox
import CoreMediaIO
import SwiftUI
import SystemExtensions

let extensionID = "io.github.kiyoctl.KiyoDriver.Camera"

final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate, OSSystemExtensionRequestDelegate {
    static weak var shared: Controller?
    var window: NSWindow!
    var model: StudioModel!
    var statusItem: NSStatusItem!
    var statusMenu: NSMenu!
    var popover: NSPopover?
    var privacyItem: NSMenuItem!
    var hotKey: EventHotKeyRef?
    var gamerHotKey: EventHotKeyRef?
    var quitWhenDone = false
    var uninstalling = false

    func applicationDidFinishLaunching(_ n: Notification) {
        let args = CommandLine.arguments
        if args.contains("uninstall") { quitWhenDone = true; uninstallEverything(); return }
        if args.contains("install") || args.contains("remove") {
            quitWhenDone = true
            if args.contains("install") { install() } else { remove() }
            return
        }
        // Terms first: nothing is installed, updated or downloaded until the person clicks OK.
        guard Terms.ask() else { NSApp.terminate(nil); return }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if let i = args.firstIndex(of: "--compare"), i + 1 < args.count {
            // Headless: test every camera for a few seconds and write the numbers as JSON (no frames kept).
            let secs = args.firstIndex(of: "--seconds").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 5
            HeadlessCompare.run(to: args[i + 1], seconds: secs, kiyoPro: args.contains("--kiyo-pro"))
            return
        }
        if args.contains("--guard-shot") {
            // Headless proof: arm Guard, grab one frame, write it, report the count, exit.
            StealthGuard.shared.arm()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let n = StealthGuard.shared.shots
                FileHandle.standardError.write(Data("guard-shot: \(n) saved to \(StealthGuard.shared.folder.path)\n".utf8))
                exit(n > 0 ? 0 : 2)
            }
            return
        }
        model = StudioModel()
        model.onInstall = { [weak self] in self?.install() }
        model.onRemove = { [weak self] in self?.remove() }
        model.onUninstall = { [weak self] in self?.uninstallEverything() }
        model.onCheckExtension = { [weak self] in self?.checkExtension() }
        let bench = CheckBench.runIfAsked(model)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Kiyo Studio"
        window.minSize = NSSize(width: 960, height: 620)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: StudioView(m: model))
        window.center()
        if !args.contains("--background") { showWindow() }
        setupMenuBar()
        // `--popover` opens the menu-bar popover at launch (for screenshots and checks).
        if args.contains("--popover") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.statusClicked() } }
        // A bench copy only measures: it never updates the installed camera or checks for updates.
        if !bench { autoUpgrade(); model.startDailyUpdateCheck() }
    }

    func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Kiyo Studio")
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Open Kiyo Studio", action: #selector(showWindow), keyEquivalent: "o").target = self
        menu.addItem(.separator())
        privacyItem = NSMenuItem(title: "Camera off  (⌃⌥⌘K)", action: #selector(privacyClicked), keyEquivalent: "")
        privacyItem.target = self
        privacyItem.image = NSImage(systemSymbolName: "video.slash", accessibilityDescription: "Camera off")
        menu.addItem(privacyItem)
        let sig = SelfCheck.checkApp()
        let sigItem = NSMenuItem(title: sig.ok ? "Signed ✓" : "Not genuine: \(sig.detail)", action: nil, keyEquivalent: "")
        sigItem.isEnabled = false
        menu.addItem(sigItem)
        if !sig.ok { say("Kiyo Studio failed its signature check (\(sig.detail)). Get it again from the official release.") }
        menu.addItem(.separator())
        for (title, sel) in [("Mirror", #selector(toggleMirror)), ("Screen coach", #selector(toggleCoach)),
                             ("Background blur", #selector(toggleBlur)), ("Follow me", #selector(toggleFrame)),
                             ("Eye contact", #selector(toggleEyes)), ("No effects", #selector(clearFX)),
                             ("Straight lens (197)", #selector(straight))] {
            menu.addItem(withTitle: title, action: sel, keyEquivalent: "").target = self
        }
        let presets = NSMenuItem(title: "Zoom presets", action: nil, keyEquivalent: "")
        presets.submenu = NSMenu()
        presets.submenu?.delegate = self
        presets.submenu?.identifier = NSUserInterfaceItemIdentifier("zoomPresets")
        menu.addItem(presets)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Kiyo Studio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        // Left click: quick popover. Double click: Studio. Right-click: favorites. Option-click: this menu.
        statusMenu = menu
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        Controller.shared = self
        registerHotKey()
        Gamer.trackFront()
        Gamer.shared.start()
        showPrivacy(FXLink.read("kpv ") == "on")
        statusItem.isVisible = UserDefaults.standard.object(forKey: "ShowMenuBarIcon") as? Bool ?? true
    }

    // Kill switch: the Kiyo Pro camera sends a black "Camera off" picture and closes the real camera.
    // kiyoctl does the switch so it lands in the guard log; without kiyoctl, set the camera directly.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.identifier?.rawValue == "zoomPresets" { fillZoomPresets(menu); return }
        showPrivacy(FXLink.read("kpv ") == "on")
    }

    @objc func privacyClicked() { togglePrivacy(via: "menu") }

    // MARK: kiyostudio:// links and Shortcuts
    // kiyostudio://camera/off|on|toggle, profile/<name>, mirror/on|off|toggle, blur/on|off|toggle, open.
    // Any app or web page can open a link, so turning the camera ON always asks first; OFF never does.
    func application(_ app: NSApplication, open urls: [URL]) {
        for u in urls { _ = handle(url: u) }
    }

    @discardableResult
    func handle(url: URL) -> String {
        guard url.scheme == "kiyostudio", model != nil else { return "not a kiyostudio link" }
        let parts = ([url.host ?? ""] + url.pathComponents.filter { $0 != "/" }).map { $0.removingPercentEncoding ?? $0 }
        let what = parts.first?.lowercased() ?? "", arg = parts.count > 1 ? parts[1] : ""
        func flag(_ cur: Bool) -> Bool? { arg == "on" ? true : arg == "off" ? false : arg == "toggle" ? !cur : nil }
        switch what {
        case "camera":
            let off = FXLink.read("kpv ") == "on"
            guard let wantOn = flag(off) else { return "camera needs on, off or toggle" }
            return setCamera(on: wantOn, via: "url")
        case "profile":
            guard model.profiles.contains(arg) else { return "no profile named \(arg)" }
            model.switchProfile(arg); return "profile \(arg)"
        case "mirror":
            guard let v = flag(model.fx.mirror) else { return "mirror needs on, off or toggle" }
            model.fx.mirror = v; return "mirror \(v ? "on" : "off")"
        case "blur":
            guard let v = flag(model.fx.bg == "blur") else { return "blur needs on, off or toggle" }
            model.fx.bg = v ? "blur" : "none"; return "blur \(v ? "on" : "off")"
        case "open", "":
            showWindow(); return "opened"
        default:
            return "unknown link \(what)"
        }
    }

    /// Camera off is always allowed. Camera on from a link or Shortcut asks the person first.
    func setCamera(on: Bool, via: String) -> String {
        let isOff = FXLink.read("kpv ") == "on"
        if on != isOff { return on ? "camera already on" : "camera already off" }
        if on {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Turn the camera back on?"
            a.informativeText = "A link or Shortcut (\(via)) asked Kiyo Studio to turn the real camera on."
            a.addButton(withTitle: "Turn on"); a.addButton(withTitle: "Keep off")
            guard a.runModal() == .alertFirstButtonReturn else { return "kept off" }
        }
        togglePrivacy(via: via)
        return on ? "camera on" : "camera off"
    }

    /// Menu-bar clicks. Left: quick popover. Double left: open Studio. Right or Control-click: your pinned
    /// favorites, one click each. Option-click (left or right): the full menu.
    @objc func statusClicked() {
        let e = NSApp.currentEvent
        if model == nil || e?.modifierFlags.contains(.option) == true { showMenu(statusMenu); return }
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            showMenu(favoritesMenu()); return
        }
        if (e?.clickCount ?? 1) >= 2 { popover?.performClose(nil); showWindow(); return }
        if let p = popover, p.isShown { p.performClose(nil); return }
        let p = popover ?? {
            let p = NSPopover()
            p.behavior = .transient
            p.appearance = NSAppearance(named: .darkAqua)
            p.contentViewController = NSHostingController(rootView: QuickPanel(m: model,
                open: { [weak self] in self?.popover?.performClose(nil); self?.showWindow() },
                privacy: { [weak self] in self?.togglePrivacy(via: "popover") }))
            popover = p
            return p
        }()
        model.refreshHardware()
        if let b = statusItem.button { p.show(relativeTo: b.bounds, of: b, preferredEdge: .minY) }
    }

    func showMenu(_ menu: NSMenu) {
        popover?.performClose(nil)
        statusItem.menu = menu
        statusItem.button?.performClick(nil)   // shows the menu
        statusItem.menu = nil
    }

    /// The right-click menu: only the features pinned in Studio, each with its on/off check.
    func favoritesMenu() -> NSMenu {
        let menu = NSMenu()
        let pins = LayoutModel.shared.pins
        if pins.isEmpty {
            let hint = NSMenuItem(title: "No favorites yet: in Studio, right-click a switch > Pin to screen", action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
        }
        for (i, pin) in pins.enumerated() {
            let item = NSMenuItem(title: pin.label.capitalized, action: #selector(favoriteClicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.representedObject = pin.id
            item.image = NSImage(systemSymbolName: pin.icon, accessibilityDescription: pin.label)
            if let on = model.switchOn(pin.id) { item.state = on ? .on : .off }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Kiyo Studio", action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "All options…  (Option-click)", action: #selector(showFullMenu), keyEquivalent: "").target = self
        return menu
    }

    @objc func favoriteClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        if model.switchOn(id) != nil { model.flipSwitch(id); return }
        // A pinned tab or area: open Studio there.
        if id.hasPrefix("tab:") { model.tab = String(id.dropFirst(4)) }
        else if id.hasPrefix("sub:") { model.tab = String(id.dropFirst(4).split(separator: ":").first ?? "") }
        showWindow()
    }

    func applicationWillTerminate(_ n: Notification) { Gamer.shared.stop() }

    @objc func showFullMenu() { DispatchQueue.main.async { self.showMenu(self.statusMenu) } }

    func togglePrivacy(via: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let before = FXLink.read("kpv ")
            // kiyoctl missing or too old (before 0.4): it did not switch, so set the camera directly.
            if Kiyoctl.run(["privacy", "toggle", "--via", via]).code != 0, FXLink.read("kpv ") == before,
               let st = FXLink.stream() {
                var a = CMIOObjectPropertyAddress(mSelector: 0x6b707620 /* 'kpv ' */,
                                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
                var v: CFString = (before == "on" ? "off" : "on") as CFString
                _ = CMIOObjectSetPropertyData(st, &a, 0, nil, UInt32(MemoryLayout<CFString>.size), &v)
                Thread.sleep(forTimeInterval: 0.3)
            }
            let state = FXLink.read("kpv ")
            DispatchQueue.main.async {
                self.showPrivacy(state == "on")
                self.say(state == nil ? "Camera off needs the Kiyo Pro camera from Kiyo Studio 0.4."
                         : state == "on" ? "Camera OFF: apps see a black picture; the real camera is closed."
                         : "Camera ON.")
            }
        }
    }

    func showPrivacy(_ on: Bool) {
        privacyItem?.state = on ? .on : .off
        model?.flashOn = !on
        statusItem?.button?.image = NSImage(systemSymbolName: on ? "video.slash.fill" : "camera.aperture",
                                            accessibilityDescription: on ? "Kiyo Studio: camera off" : "Kiyo Studio")
    }

    /// Global hotkey Control-Option-Command-K. Carbon hot keys need no Accessibility permission and see no other keys.
    func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, ev, _ in
            var hk = EventHotKeyID()
            GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            DispatchQueue.main.async {
                if hk.id == 2 { Gamer.shared.toggle(via: "hotkey") } else { Controller.shared?.togglePrivacy(via: "hotkey") }
            }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4b59_4f4b) /* 'KYOK' */, id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_K), UInt32(controlKey | optionKey | cmdKey), id,
                            GetApplicationEventTarget(), 0, &hotKey)
        // GAMER on/off: Control-Option-G.
        RegisterEventHotKey(UInt32(kVK_ANSI_G), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: OSType(0x4b59_4f4b), id: 2), GetApplicationEventTarget(), 0, &gamerHotKey)
    }

    @objc func showWindow() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    @objc func toggleMirror() { model.fx.mirror.toggle() }
    @objc func toggleCoach() { model.coach.on ? model.stopCoach() : model.startCoach(); model.tab = "COACH"; showWindow() }
    @objc func toggleBlur() { model.fx.bg = model.fx.bg == "blur" ? "none" : "blur" }
    @objc func toggleFrame() { model.fx.frame.toggle() }
    @objc func toggleEyes() { model.fx.eyes.toggle() }
    @objc func clearFX() { let s = model.fx.sharpen; var f = FXSettings(); f.sharpen = s; model.fx = f }
    @objc func zoomPreset(_ sender: NSMenuItem) {
        let n = String(sender.tag)
        DispatchQueue.global().async {
            let r = Kiyoctl.run(["zoom-preset", n])
            DispatchQueue.main.async { self.model.message = r.code == 0 ? "Zoom preset \(n)" : r.out; self.model.refreshHardware() }
        }
    }
    /// Fills the Zoom presets submenu from `kiyoctl zoom-preset list` each time it opens.
    func fillZoomPresets(_ m: NSMenu) {
        m.removeAllItems()
        let lines = Kiyoctl.run(["zoom-preset", "list"]).out.split(separator: "\n")
        for n in 1...5 {
            // kiyoctl prints saved slots as "N=zoom,pan,tilt".
            let v = lines.first { $0.hasPrefix("\(n)=") }?.dropFirst(2).split(separator: ",") ?? []
            let detail = v.isEmpty ? "" : "zoom \(v[0])"
            let it = NSMenuItem(title: detail.isEmpty ? "Preset \(n)" : "Preset \(n)  (\(detail))", action: #selector(zoomPreset(_:)), keyEquivalent: "")
            it.tag = n; it.target = self
            m.addItem(it)
        }
        m.addItem(.separator())
        let tip = NSMenuItem(title: "Save one: kiyoctl zoom-preset N save", action: nil, keyEquivalent: ""); tip.isEnabled = false
        m.addItem(tip)
    }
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

    /// Status only: asks macOS whether the camera extension is enabled, waiting for approval, or absent.
    var statusRequest: OSSystemExtensionRequest?
    func checkExtension() {
        guard statusRequest == nil else { return }
        let r = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: extensionID, queue: .main)
        r.delegate = self; statusRequest = r
        OSSystemExtensionManager.shared.submitRequest(r)
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let current = properties.filter { !$0.isUninstalling }
        model?.extSystem = current.contains { $0.isEnabled } ? .enabled
            : current.contains { $0.isAwaitingUserApproval } ? .awaitingApproval : .missing
        if request === statusRequest { statusRequest = nil; return }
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
        // Every install asks again: the person reads the terms and clicks OK, or nothing happens.
        guard Terms.ask(always: true) else {
            say("Not installed: the terms were not accepted.")
            if quitWhenDone { exit(1) }
            return
        }
        say("Asking macOS to install Kiyo Pro…")
        model?.installStage = 1
        // Let go of the camera first: macOS can only swap a camera extension right away when no app holds it.
        if let m = model { if m.coach.on { m.stopCoach() }; m.preview.stop() }
        let r = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: extensionID, queue: .main)
        r.delegate = self; OSSystemExtensionManager.shared.submitRequest(r)
    }

    var removeRequest: OSSystemExtensionRequest?
    @objc func remove() {
        say("Asking macOS to remove Kiyo Pro…")
        let r = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: extensionID, queue: .main)
        r.delegate = self; removeRequest = r; OSSystemExtensionManager.shared.submitRequest(r)
    }

    /// UNINSTALL ALL: the camera erases its own settings, launch at login stops, the camera is removed, every
    /// file Kiyo Studio and kiyoctl wrote is deleted, and the app goes to the Trash.
    @objc func uninstallEverything() {
        guard Uninstaller.confirm() else { if quitWhenDone { exit(1) }; return }
        uninstalling = true
        if let m = model { if m.coach.on { m.stopCoach() }; m.preview.stop() }
        say(Uninstaller.wipeCamera() ? "Kiyo Pro erased its settings." : "Kiyo Pro is not running; nothing to erase there.")
        Uninstaller.stopLaunchAtLogin()
        say("Asking macOS to remove Kiyo Pro…")
        let r = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: extensionID, queue: .main)
        r.delegate = self; OSSystemExtensionManager.shared.submitRequest(r)
    }

    func finishUninstall(cameraRemoved: Bool) {
        uninstalling = false
        let left = Uninstaller.removeFiles()
        var note = left.isEmpty ? "Every Kiyo Studio and kiyoctl file is gone." : "Could not delete: \(left.joined(separator: ", "))."
        if !cameraRemoved { note += " The Kiyo Pro camera was not removed (it may not have been installed)." }
        Uninstaller.trashApp { ok in
            let a = NSAlert()
            a.messageText = "Kiyo Studio is uninstalled"
            a.informativeText = note + (ok ? " The app is in the Trash; empty it to finish." : " Drag the app to the Trash to finish.")
                + " A restart finishes removing the camera."
            self.say(a.informativeText)
            if !self.quitWhenDone { a.runModal() }
            // Our own settings may have been saved again while running: erase them on the way out.
            UserDefaults.standard.removePersistentDomain(forName: Uninstaller.bundleID)
            NSApp.terminate(nil)
        }
    }

    func say(_ s: String) { model?.message = s; print(s); fflush(stdout) }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        model?.installStage = 2
        model?.extSystem = .awaitingApproval
        say("Waiting for you: System Settings > General > Login Items & Extensions > Camera Extensions, turn on Kiyo Pro.")
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if request === statusRequest { statusRequest = nil; return }
        if request === propsRequest { return }
        if uninstalling { finishUninstall(cameraRemoved: true); return }
        if request === removeRequest {
            removeRequest = nil
            model?.installStage = 0
            model?.needsRestart = result != .completed
            say(result == .completed ? "Kiyo Pro camera removed."
                : "Kiyo Pro camera will be removed when the Mac restarts. Click RESTART MAC when you are ready.")
        } else if result == .completed {
            say("Kiyo Pro camera installed: version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?").")
            model?.installStage = 3
            verifyLive()
        } else {
            say("The new Kiyo Pro camera (version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")) is ready. Restart the Mac to finish (the old one keeps working until then).")
            model?.installStage = 3
            model?.needsRestart = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.model?.preview.start() }
        checkExtension()   // the header button follows the install or removal that just finished
        if quitWhenDone { NSApp.terminate(nil) }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if request === statusRequest { statusRequest = nil; model?.extSystem = .unknown; return }
        if request === propsRequest { return }
        if uninstalling { say("Camera: \(error.localizedDescription)"); finishUninstall(cameraRemoved: false); return }
        say("Failed: \(error.localizedDescription)")
        model?.preview.start()
        if quitWhenDone { exit(1) }
    }
}

if SelfCheck.denyDebugger() { NSLog("kiyo: a debugger was attached at launch") }
let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.regular)
app.run()


/// Menu-bar popover: the profiles and the sliders people change most, one click from the menu bar.
struct QuickPanel: View {
    @ObservedObject var m: StudioModel
    var open: () -> Void
    var privacy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("KIYO STUDIO").font(.system(size: 11, weight: .heavy)).tracking(2).foregroundStyle(Theme.neon)
                Spacer()
                Button(m.flashOn ? "CAMERA OFF" : "CAMERA ON", action: privacy)
                    .buttonStyle(OutlineButtonStyle(color: m.flashOn ? Theme.danger : Theme.neon))
            }
            Text("PROFILE").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(Theme.secondary)
            FlowRow(m.profiles.isEmpty ? [m.profile] : m.profiles) { p in
                Button(p) { m.switchProfile(p) }
                    .buttonStyle(OutlineButtonStyle(color: p == m.profile ? Theme.glow : Theme.secondary))
            }
            NeonSlider(title: "Exposure", value: $m.fx.exposure, range: -1...1, displayValue: String(format: "%+.2f EV", m.fx.exposure))
            NeonSlider(title: "Brightness", value: $m.fx.brightness, range: -0.3...0.3, displayValue: String(format: "%+.2f", m.fx.brightness))
            NeonSlider(title: "Warmth", value: $m.fx.warmth, range: -1...1, displayValue: String(format: "%+.2f", m.fx.warmth))
            if let z = m.hw["zoom-abs"], let lo = z.min, let hi = z.max, hi > lo {
                NeonSlider(title: "Zoom", value: m.hwBinding("zoom-abs"), range: Double(lo)...Double(hi), displayValue: "\(z.value)")
            }
            HStack {
                Toggle("Mirror", isOn: $m.fx.mirror)
                Toggle("Blur", isOn: Binding(get: { m.fx.bg == "blur" }, set: { m.fx.bg = $0 ? "blur" : "none" }))
                Spacer()
                Button("OPEN STUDIO", action: open).buttonStyle(OutlineButtonStyle())
            }.toggleStyle(.checkbox).font(.system(size: 11))
        }
        .padding(16)
        .frame(width: 300)
        .background(Theme.canvas)
    }
}

/// Simple wrapping row for a few short buttons.
struct FlowRow<Content: View>: View {
    let items: [String]
    let content: (String) -> Content
    init(_ items: [String], @ViewBuilder content: @escaping (String) -> Content) { self.items = items; self.content = content }
    var body: some View {
        let rows = stride(from: 0, to: items.count, by: 3).map { Array(items[$0..<min($0 + 3, items.count)]) }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.self) { r in HStack(spacing: 6) { ForEach(r, id: \.self) { content($0) } } }
        }
    }
}
