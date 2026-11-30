// KiyoBar - a menu-bar panel with sliders for a Razer Kiyo (or any UVC webcam) on macOS.
//
// It is a thin face on the `kiyoctl` command-line tool that ships inside the app bundle:
// every slider runs `kiyoctl set ...`, so the two can never disagree.
//
//   KiyoBar                 lives in the menu bar
//   KiyoBar --window        the same panel as a normal window
//   KiyoBar --snapshot f.png  draw the panel to a PNG and quit (used by the tests)
//   KiyoBar --poke brightness 120  move one slider as a drag would and quit (used by the tests)
//
// Copyright (c) 2026 Mauricio Alonso Moya Tapia. MIT License, see LICENSE.
// Not affiliated with or endorsed by Razer Inc.

import AppKit

struct Info { var value = 0, min = 0, max = 0; var hasRange = false }

/// Runs the bundled kiyoctl. One serial queue, so camera requests never overlap.
final class Tool {
    static let queue = DispatchQueue(label: "kiyoctl")
    static let path: String = {
        let inBundle = Bundle.main.path(forResource: "kiyoctl", ofType: nil)
        let beside = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("kiyoctl").path
        return inBundle ?? (FileManager.default.isExecutableFile(atPath: beside) ? beside : "/usr/local/bin/kiyoctl")
    }()

    @discardableResult static func run(_ args: [String]) -> (ok: Bool, out: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (false, "kiyoctl not found at \(path)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus == 0, String(data: data, encoding: .utf8) ?? "")
    }

    static func show() -> (name: String, controls: [String: Info])? {
        let r = run(["show", "--json"])
        guard r.ok, let obj = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any],
              let ctl = obj["controls"] as? [String: [String: Any]] else { return nil }
        var out: [String: Info] = [:]
        for (k, v) in ctl {
            var i = Info()
            i.value = v["value"] as? Int ?? 0
            if let lo = v["min"] as? Int, let hi = v["max"] as? Int, lo < hi { i.min = lo; i.max = hi; i.hasRange = true }
            out[k] = i
        }
        return (obj["camera"] as? String ?? "camera", out)
    }
}

final class Panel: NSObject {
    let view = NSStackView()
    let status = NSTextField(labelWithString: "")
    let lens = NSTextField(labelWithString: "")   // Kiyo: lens straight / crooked
    var sliders: [String: NSSlider] = [:], numbers: [String: NSTextField] = [:], checks: [String: NSButton] = [:]
    var pending: [String: Int] = [:]   // newest value per control still waiting to be sent

    // (control, label, the auto switch that governs it, the value that means "auto is on")
    let rows: [(String, String, String?, Int)] = [
        ("focus-abs", "Focus", "auto-focus", 1),
        ("exposure-time-abs", "Exposure", "auto-exposure-mode", 8),
        ("white-balance-temp", "White balance", "auto-white-balance-temp", 1),
        ("zoom-abs", "Zoom", nil, 0), ("brightness", "Brightness", nil, 0), ("contrast", "Contrast", nil, 0),
        ("saturation", "Color", nil, 0), ("sharpness", "Sharpness", nil, 0), ("gain", "Gain", nil, 0),
    ]

    override init() {
        super.init()
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 6
        view.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        build()
    }

    func build() {
        view.arrangedSubviews.forEach { $0.removeFromSuperview() }
        sliders = [:]; numbers = [:]; checks = [:]
        guard let cam = Tool.show() else {
            view.addArrangedSubview(NSTextField(labelWithString: "No camera found. Plug it in, then press Refresh."))
            view.addArrangedSubview(buttons([("Refresh", #selector(refresh)), ("Quit", #selector(quit))]))
            return
        }
        let title = NSTextField(labelWithString: cam.name)
        title.font = .boldSystemFont(ofSize: 13)
        view.addArrangedSubview(title)
        for (name, label, auto, autoOn) in rows {
            guard let c = cam.controls[name], c.hasRange else { continue }
            let l = NSTextField(labelWithString: label)
            l.widthAnchor.constraint(equalToConstant: 92).isActive = true
            let s = NSSlider(value: Double(c.value), minValue: Double(c.min), maxValue: Double(c.max), target: self, action: #selector(slid(_:)))
            s.identifier = NSUserInterfaceItemIdentifier(name)
            s.isContinuous = name != "focus-abs"   // a focus move takes seconds: send it on release only
            s.widthAnchor.constraint(equalToConstant: 170).isActive = true
            let n = NSTextField(labelWithString: "\(c.value)")
            n.alignment = .right
            n.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            n.widthAnchor.constraint(equalToConstant: 40).isActive = true
            var parts: [NSView] = [l, s, n]
            if let auto = auto, let a = cam.controls[auto] {
                let on = auto == "auto-exposure-mode" ? a.value != 1 : a.value == autoOn
                let b = NSButton(checkboxWithTitle: "Auto", target: self, action: #selector(toggled(_:)))
                b.identifier = NSUserInterfaceItemIdentifier(auto)
                b.state = on ? .on : .off
                s.isEnabled = !on
                checks[auto] = b
                parts.append(b)
            }
            sliders[name] = s; numbers[name] = n
            let row = NSStackView(views: parts)
            row.spacing = 8
            view.addArrangedSubview(row)
        }
        if cam.name.contains("Kiyo") {
            lens.font = .systemFont(ofSize: 12, weight: .semibold)
            lens.stringValue = "Lens: checking…"
            lens.textColor = .secondaryLabelColor
            view.addArrangedSubview(NSStackView(views: [lens, buttons([("Straighten lens", #selector(straighten))])]))
            checkLens()
        }
        view.addArrangedSubview(buttons([("Screen preset", #selector(screenPreset)), ("Defaults", #selector(defaults)), ("Save", #selector(save)), ("Load", #selector(load))]))
        view.addArrangedSubview(buttons([("Refresh", #selector(refresh)), ("Quit", #selector(quit))]))
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)
        status.stringValue = "Changes apply at once, also while another app uses the camera."
        view.addArrangedSubview(status)
    }

    func buttons(_ list: [(String, Selector)]) -> NSStackView {
        let row = NSStackView(views: list.map { title, sel in
            let b = NSButton(title: title, target: self, action: sel)
            b.bezelStyle = .rounded
            b.controlSize = .small
            return b
        })
        row.spacing = 6
        return row
    }

    /// Send the newest value of each control; older ones still queued are dropped.
    func send(_ name: String, _ value: Int) {
        let first = pending[name] == nil
        pending[name] = value
        guard first else { return }
        Tool.queue.async {
            var v = 0
            DispatchQueue.main.sync { v = self.pending[name] ?? value; self.pending[name] = nil }
            let r = name == "focus-abs" ? Tool.run(["focus", "\(v)"]) : Tool.run(["set", name, "\(v)"])
            DispatchQueue.main.async { self.status.stringValue = r.ok ? "\(name) = \(v)" : r.out.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }

    func job(_ args: [String], _ doing: String) {
        status.stringValue = doing
        Tool.queue.async {
            let r = Tool.run(args)
            DispatchQueue.main.async { self.build(); self.status.stringValue = r.out.split(separator: "\n").last.map(String.init) ?? (r.ok ? "done" : "failed") }
        }
    }

    @objc func slid(_ s: NSSlider) {
        guard let name = s.identifier?.rawValue else { return }
        numbers[name]?.stringValue = "\(s.integerValue)"
        if name == "focus-abs" { status.stringValue = "Moving the lens (about 8 s)…" }
        send(name, s.integerValue)
    }

    @objc func toggled(_ b: NSButton) {
        guard let name = b.identifier?.rawValue else { return }
        let on = b.state == .on
        guard name == "auto-exposure-mode", on else {
            job(["set", name, on ? "1" : "0"], "…")   // exposure mode 1 is manual
            return
        }
        // Auto exposure is mode 8 on most cameras (the Kiyo too) and mode 2 on some: take the first one the camera accepts.
        status.stringValue = "…"
        Tool.queue.async {
            var r = Tool.run(["set", name, "8"])
            if !r.ok { r = Tool.run(["set", name, "2"]) }
            DispatchQueue.main.async { self.build(); self.status.stringValue = r.ok ? "auto exposure on" : r.out.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }

    /// Show what `kiyoctl straight --check` says: the 3x3 sharpness grid is even (straight) or not (crooked).
    func checkLens() {
        Tool.queue.async {
            let r = Tool.run(["straight", "--check"])
            let last = r.out.split(separator: "\n").last.map(String.init) ?? ""
            DispatchQueue.main.async { self.showLens(r.ok, last) }
        }
    }

    func showLens(_ ok: Bool, _ line: String) {
        if line.hasPrefix("lens straight") || line.hasPrefix("lens held straight") {
            lens.stringValue = "Lens straight ✓"; lens.textColor = .systemGreen
        } else if line.hasPrefix("lens crooked") || line.hasPrefix("lens went crooked") {
            lens.stringValue = "Lens crooked ✗"; lens.textColor = .systemRed
        } else {
            lens.stringValue = "Lens: unknown"; lens.textColor = .secondaryLabelColor
        }
        lens.toolTip = line
    }

    @objc func straighten() {
        lens.stringValue = "Straightening…"; lens.textColor = .secondaryLabelColor
        status.stringValue = "Kick to 232, set 197, check the picture (up to 6 tries)…"
        Tool.queue.async {
            let r = Tool.run(["straight"])
            let last = r.out.split(separator: "\n").last.map(String.init) ?? ""
            DispatchQueue.main.async { self.showLens(r.ok, last); self.status.stringValue = last }
        }
    }

    @objc func screenPreset() { job(["preset", "screen"], "Screen preset…") }
    @objc func defaults() { job(["preset", "default"], "Defaults…") }
    @objc func save() { job(["save"], "Saving…") }
    @objc func load() { job(["load"], "Loading (the lens move takes about 8 s)…") }
    @objc func refresh() { build() }
    @objc func quit() { NSApp.terminate(nil) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let panel = Panel()
    var item: NSStatusItem?
    var popover: NSPopover?
    var window: NSWindow?

    func host() -> NSViewController {
        let vc = NSViewController()
        vc.view = panel.view
        return vc
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let v = panel.view
            v.layoutSubtreeIfNeeded()
            v.frame = NSRect(origin: .zero, size: v.fittingSize)
            let w = NSWindow(contentRect: v.frame, styleMask: [.titled], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .aqua)   // light, so the picture is the same on every Mac
            w.contentView = v
            v.layoutSubtreeIfNeeded()
            if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                // the panel itself is see-through (the popover or window paints behind it), so paint a backing here
                let img = NSImage(size: v.bounds.size)
                img.lockFocus()
                NSColor.white.setFill()
                v.bounds.fill()
                rep.draw(in: v.bounds)
                img.unlockFocus()
                if let tiff = img.tiffRepresentation, let out = NSBitmapImageRep(data: tiff) {
                    try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
                }
            }
            print("controls shown: \(panel.sliders.keys.sorted().joined(separator: ", "))")
            NSApp.terminate(nil)
            return
        }
        if let i = args.firstIndex(of: "--poke"), i + 2 < args.count, let s = panel.sliders[args[i + 1]], let n = Double(args[i + 2]) {
            s.doubleValue = n          // the same path a drag takes: slider -> slid -> kiyoctl
            panel.slid(s)
            Tool.queue.async { DispatchQueue.main.async { print(self.panel.status.stringValue); NSApp.terminate(nil) } }
            return
        }
        if args.contains("--window") {
            NSApp.setActivationPolicy(.regular)
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "KiyoBar"
            w.contentViewController = host()
            w.center()
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            window = w
            return
        }
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if #available(macOS 11.0, *), let img = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Camera controls") {
            it.button?.image = img
        } else {
            it.button?.title = "Kiyo"
        }
        it.button?.target = self
        it.button?.action = #selector(togglePopover)
        item = it
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = host()
        popover = p
    }

    @objc func togglePopover() {
        guard let p = popover, let b = item?.button else { return }
        if p.isShown { p.performClose(nil) } else {
            panel.build()   // read the camera fresh each time it opens
            p.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
            p.contentViewController?.view.window?.makeKey()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { window != nil }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
