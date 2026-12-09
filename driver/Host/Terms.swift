// Terms and clean uninstall (0.4 PR 6).
// Terms: shown at first launch and before every install, the same text as TERMS.md in the repo (test-guard.sh
// checks they match). Nothing is installed until the person clicks OK.
// Uninstall: removes the Kiyo Pro camera and everything Kiyo Studio and kiyoctl wrote on this Mac, then moves
// the app to the Trash. Honest limit: macOS keeps its own system log (unified log) and clears it by itself; no
// app can delete those entries.
import AppKit
import ServiceManagement

enum Terms {
    static let version = 1
    private static let key = "termsAccepted"
    static var accepted: Bool { UserDefaults.standard.integer(forKey: key) >= version }
    /// Accepted since this launch: an install right after the first-launch terms does not ask twice.
    private static var okThisRun = false

    static let text = """
        Terms version 1. Read this before you download, build or install. Accept it only if you agree.

        WHAT THIS SOFTWARE DOES
        - kiyoctl changes the settings of a Razer Kiyo camera on a Mac (focus, exposure, white balance, zoom) and can log which apps use your camera. The log stays on this Mac.
        - Kiyo Studio installs the "Kiyo Pro" virtual camera and adds effects (background, light, framing). Every camera frame is processed on this Mac and only shown on screen.

        WHAT THIS SOFTWARE DOES NOT DO
        - It does not sell anything: no ads, no purchases, no subscriptions, no paid features.
        - It does not inject data, text, prompts or code into other apps, websites or AI tools.
        - It does not download, upload, copy or transfer your personal data. Camera frames never leave this Mac.
        - It has no telemetry, no analytics, no tracking and no profiling of any kind, and no account.
        - It goes online only when you ask it to: CHECK FOR UPDATES (GitHub's public release page) and a background picture you pick from a gallery or a link.

        NO LIABILITY
        This is free, open-source software under the MIT License, provided "as is", without warranty of any kind. You use it at your own risk. To the fullest extent the law allows, the author, Mauricio Alonso Moya Tapia, is not liable for any claim, damage, loss or other liability (legal, civil or of any other kind) that comes from using it, from being unable to use it, or from anything connected with it.

        TRADEMARKS AND LOOK
        - "Razer", "Kiyo" and every Razer name, logo and image belong to Razer Inc. This is an independent driver, not made, endorsed or supported by Razer. It exists only because Razer ships no driver for the Kiyo on Mac. Any resemblance to Razer's brand or images only says which camera it works with, and all those rights stay with Razer Inc.
        - Kiyo Studio's colors may look like NVIDIA's platform. That look belongs to NVIDIA Corporation: where it is too similar, all those rights are NVIDIA's. This software has no link to NVIDIA.

        REMOVE EVERYTHING
        You can remove it all at any time: in Kiyo Studio click UNINSTALL ALL (or run "KiyoDriver.app/Contents/MacOS/KiyoDriver uninstall"); for kiyoctl run "make uninstall" and "make uninstall-data". Your settings, profiles, logs, pictures and folders are deleted. Only what macOS keeps by itself stays (its own system log, which it clears on its own); the README lists it.

        Click OK to accept these terms and install. If you do not accept, click Quit: nothing is installed.
        """

    /// Shows the terms and returns true only when the person clicks OK. `always`: ask even if accepted before.
    static func ask(always: Bool = false) -> Bool {
        if okThisRun || (accepted && !always) { return true }
        let a = NSAlert()
        a.messageText = "Kiyo Studio: terms of use"
        a.informativeText = "Read the terms below. Click OK to accept them and install. Quit installs nothing."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 340))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTextView(frame: scroll.bounds)
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = .systemFont(ofSize: 12)
        tv.string = text
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 6, height: 6)
        scroll.documentView = tv
        a.accessoryView = scroll
        a.addButton(withTitle: "OK, accept and install")
        a.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(version, forKey: key)
        okThisRun = true
        return true
    }
}

enum Uninstaller {
    static let bundleID = "io.github.kiyoctl.KiyoDriver"

    /// Every file and folder Kiyo Studio, the camera's shared folder and kiyoctl write for this user.
    static var paths: [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let lib = home.appendingPathComponent("Library")
        var list = [
            lib.appendingPathComponent("Application Support/Kiyo Studio"),
            lib.appendingPathComponent("Preferences/\(bundleID).plist"),
            lib.appendingPathComponent("Caches/\(bundleID)"),
            lib.appendingPathComponent("HTTPStorages/\(bundleID)"),
            lib.appendingPathComponent("HTTPStorages/\(bundleID).binarycookies"),
            lib.appendingPathComponent("WebKit/\(bundleID)"),
            lib.appendingPathComponent("Saved Application State/\(bundleID).savedState"),
            home.appendingPathComponent(".kiyoctl"),
            home.appendingPathComponent(".kiyoctl-guard.log"),
            home.appendingPathComponent(".kiyoctl-screen"),
            home.appendingPathComponent(".kiyoctl.d"),
        ]
        // The app group folder shared with the camera (background pictures).
        if let media = SharedMedia.folder { list.append(media.deletingLastPathComponent()) }
        return list
    }

    static func confirm() -> Bool {
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = "Uninstall Kiyo Studio completely?"
        a.informativeText = """
            This removes, with no way back:
            - the Kiyo Pro camera and its saved settings (kill switch, allow-list, effects)
            - your profiles, backups and background pictures
            - Kiyo Studio's settings, caches and launch at login
            - kiyoctl's saved settings, saved screen focus, per-app settings and guard log
            - Kiyo Studio itself (moved to the Trash)
            kiyoctl in /usr/local/bin stays: remove it with "sudo make uninstall".
            macOS may ask for your password to remove the camera.
            """
        a.addButton(withTitle: "Uninstall everything")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Before the camera goes: ask it to erase its own saved settings (its defaults live in its own sandbox,
    /// which Kiyo Studio cannot reach). False when the camera is not running.
    @discardableResult
    static func wipeCamera() -> Bool { FXLink.set("kwp ", "wipe") }

    static func stopLaunchAtLogin() {
        if SMAppService.mainApp.status != .notRegistered { try? SMAppService.mainApp.unregister() }
    }

    /// Deletes every path that exists; returns what is still there afterwards.
    @discardableResult
    static func removeFiles() -> [String] {
        UserDefaults.standard.removePersistentDomain(forName: bundleID)
        UserDefaults.standard.synchronize()
        let fm = FileManager.default
        var left: [String] = []
        for u in paths where fm.fileExists(atPath: u.path) {
            if (try? fm.removeItem(at: u)) == nil {
                // A container root can be protected; empty it instead.
                for c in (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: c) }
                if fm.fileExists(atPath: u.path), !((try? fm.contentsOfDirectory(atPath: u.path))?.isEmpty ?? false) {
                    left.append(u.path)
                }
            }
        }
        return left
    }

    /// Moves this app to the Trash (the person empties it).
    static func trashApp(_ done: @escaping (Bool) -> Void) {
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, err in done(err == nil) }
    }
}
