// GAMER: while a game is in front, other background apps run at Darwin background priority.
// The work is in ../../gamer.c (shared with kiyoctl and test_gamer). See docs/GAMER-PLAN.md.
// Detection runs on front-app change only (no polling); the 10 s rescan runs only while a game is ACTIVE.
import AppKit
import SwiftUI

final class Gamer: ObservableObject {
    static let shared = Gamer()

    private let d = UserDefaults.standard
    @Published var on: Bool { didSet { d.set(on, forKey: "GamerOn"); writeState(); on ? check(NSWorkspace.shared.frontmostApplication) : end() } }
    @Published var auto: Bool { didSet { d.set(auto, forKey: "GamerAuto") } }
    @Published var myGames: [String] { didSet { d.set(myGames, forKey: "GamerMyGames") } }
    @Published var keep: String { didSet { d.set(keep, forKey: "GamerKeep") } }
    @Published var never: [String] { didSet { d.set(never, forKey: "GamerNever") } }
    @Published private(set) var gameName: String?
    @Published private(set) var lowered: [String] = []

    private var game: NSRunningApplication?
    private var timer: Timer?
    private var started = false
    private let journal = Gamer.home(GAMER_JOURNAL)

    static let defaultKeep = GAMER_DEFAULT_KEEP
    static func home(_ name: String) -> String { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(name).path }

    private init() {
        on = d.bool(forKey: "GamerOn")
        auto = d.object(forKey: "GamerAuto") as? Bool ?? true
        myGames = d.stringArray(forKey: "GamerMyGames") ?? []
        keep = d.string(forKey: "GamerKeep") ?? Gamer.defaultKeep
        never = d.stringArray(forKey: "GamerNever") ?? []
    }

    /// At launch: put back anything a crash left lowered, then listen. Costs nothing while GAMER is off.
    func start() {
        guard !started else { return }
        started = true
        let r = gamer_replay(journal)
        if r > 0 { NSLog("GAMER: restored %d apps left lowered by the last run", r) }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            self?.activated(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  a.processIdentifier == self.game?.processIdentifier else { return }
            self.end()
        }
        ws.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in self?.end() }
        // `kiyoctl gamer on|off` writes ~/.kiyo-gamer and posts this.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name(GAMER_NOTE), object: nil, queue: .main) { [weak self] _ in
            self?.readState()
        }
        for s in [SIGTERM, SIGABRT] {
            signal(s) { sig in gamer_restore_all_signal(); signal(sig, SIG_DFL); raise(sig) }
        }
        readState()
        writeStatus()
    }

    /// App quit, power off, GAMER off: every lowered app back to normal.
    func stop() { end() }

    func toggle(via: String) {
        on.toggle()
        Controller.shared?.say(on ? "GAMER ON (\(via)): background apps slow down while a game is in front." : "GAMER OFF: every app back to normal.")
    }

    // MARK: detection

    private static let browsers = ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac",
                                   "company.thebrowser.Browser", "com.brave.Browser", "com.operasoftware.Opera"]

    func isGame(_ a: NSRunningApplication) -> Bool {
        let id = a.bundleIdentifier ?? ""
        if never.contains(id) { return false }
        if myGames.contains(id) { return true }
        guard auto, a.activationPolicy == .regular, !id.hasPrefix("com.apple."), !Gamer.browsers.contains(id),
              !id.lowercased().contains("kiyo") else { return false }
        if let url = a.bundleURL, let cat = Bundle(url: url)?.infoDictionary?["LSApplicationCategoryType"] as? String,
           cat == "public.app-category.games" || cat.hasSuffix("-games") { return true }
        return fullScreen(a.processIdentifier)
    }

    /// A window of this app covers a whole screen. Window bounds and owner need no Screen Recording permission.
    private func fullScreen(_ pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let screens = NSScreen.screens.map { $0.frame.size }
        for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat], let ww = b["Width"], let hh = b["Height"] else { continue }
            if screens.contains(where: { abs($0.width - ww) < 2 && abs($0.height - hh) < 2 }) { return true }
        }
        return false
    }

    private func activated(_ a: NSRunningApplication?) {
        guard on, let a else { return }
        if let g = game {
            // Alt-tab away does not end the game; the app you switch to runs at full speed until the next rescan.
            if a.processIdentifier != g.processIdentifier { gamer_restore_pid(a.processIdentifier, journal); refresh() }
            else { sweep() }
            return
        }
        check(a)
    }

    private func check(_ a: NSRunningApplication?) {
        guard on, game == nil, let a else { return }
        if isGame(a) { begin(a); return }
        // A game that goes full screen a moment after it comes to the front: look twice more, then stop.
        for delay in [2.0, 6.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.on, self.game == nil, NSWorkspace.shared.frontmostApplication == a, self.isGame(a) else { return }
                self.begin(a)
            }
        }
    }

    // MARK: lowering

    private func begin(_ a: NSRunningApplication) {
        game = a
        gameName = a.localizedName ?? a.bundleIdentifier ?? "game"
        sweep()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.sweep() }
    }

    private func sweep() {
        guard let g = game else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? g.processIdentifier
        // "Never lower for" holds bundle ids; the core matches names, so add each running one's executable name.
        let neverNames = NSWorkspace.shared.runningApplications.filter { never.contains($0.bundleIdentifier ?? "") }
            .compactMap { $0.executableURL?.lastPathComponent }
        let keepList = ([keep] + neverNames).joined(separator: ",")
        gamer_sweep(g.processIdentifier, front, getpid(), keepList, journal)
        refresh()
    }

    private func end() {
        timer?.invalidate(); timer = nil
        game = nil; gameName = nil
        gamer_restore_all(journal)
        refresh()
    }

    private func refresh() {
        lowered = (0..<Int(gamer_count())).compactMap { gamer_name(Int32($0)).map { String(cString: $0) } }
        writeStatus()
    }

    // MARK: files for kiyoctl

    var chip: String { !on ? "GAMER: OFF" : gameName == nil ? "GAMER: ON" : "GAMER: ACTIVE · \(lowered.count) apps lowered" }

    private func writeState() {
        try? (on ? "on\n" : "off\n").write(toFile: Gamer.home(GAMER_STATE), atomically: true, encoding: .utf8)
    }

    private func readState() {
        guard let s = try? String(contentsOfFile: Gamer.home(GAMER_STATE), encoding: .utf8) else { return }
        let want = s.hasPrefix("on")
        if want != on { on = want }
    }

    private func writeStatus() {
        var s = "state \(!on ? "OFF" : gameName == nil ? "ON" : "ACTIVE")\n"
        if let gameName { s += "game \(gameName)\n" }
        s += "lowered \(lowered.count)\n"
        for n in lowered { s += "  \(n)\n" }
        s += String(format: "sweeps %d\nlast-sweep-ms %.2f\nmax-sweep-ms %.2f\n", gamer_sweeps(), gamer_last_ms(), gamer_max_ms())
        try? s.write(toFile: Gamer.home(GAMER_STATUS), atomically: true, encoding: .utf8)
    }

    // MARK: lists

    /// Adds the app that was in front before you clicked in Kiyo Studio.
    func addFrontGame() {
        guard let a = NSRunningApplication(processIdentifier: Gamer.lastFront), let id = a.bundleIdentifier else { return }
        if !myGames.contains(id) { myGames.append(id) }
        never.removeAll { $0 == id }
    }

    /// The app that was in front before Kiyo Studio, for "Add the app in front".
    static var lastFront: pid_t = 0
    static func trackFront() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, a.processIdentifier != getpid() {
                lastFront = a.processIdentifier
            }
        }
    }
}

/// Header chip: GAMER: OFF / ON / ACTIVE · N apps lowered. Hover lists them; click flips GAMER.
struct GamerChip: View {
    @ObservedObject var g = Gamer.shared
    var body: some View {
        Button { g.toggle(via: "chip") } label: {
            Text(g.chip).font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(g.on ? Theme.neon : Theme.secondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background((g.on ? Theme.neon : Theme.secondary).opacity(0.08)).clipShape(Capsule())
                .overlay(Capsule().stroke((g.on ? Theme.neon : Theme.secondary).opacity(0.45)))
        }.buttonStyle(.plain)
            .help(g.lowered.isEmpty ? "GAMER (⌃⌥G): lowers background apps while a game is in front"
                  : "Lowered for \(g.gameName ?? "the game"):\n" + g.lowered.prefix(30).joined(separator: "\n")
                  + (g.lowered.count > 30 ? "\n…and \(g.lowered.count - 30) more" : ""))
            .pinMenu("sw:GAMER", "GAMER", "gamecontroller")
    }
}

/// APP tab card.
struct GamerCard: View {
    @ObservedObject var g = Gamer.shared
    @State private var newKeep = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToggleRow(title: "GAMER", subtitle: "While a game is in front, other background apps run at low priority. ⌃⌥G or kiyoctl gamer off turns it off; every app goes back when the game ends.",
                      isOn: $g.on, pin: "sw:GAMER", icon: "gamecontroller")
            ToggleRow(title: "Auto-detect games", subtitle: "Games category or a full-screen window. Off: only My games.", isOn: $g.auto)
            listRow("MY GAMES", g.myGames, remove: { id in g.myGames.removeAll { $0 == id } }) {
                Button("ADD THE APP IN FRONT") { g.addFrontGame() }.buttonStyle(OutlineButtonStyle())
                    .help("Switch to the game, then back here and click: it adds the app you came from")
            }
            listRow("NEVER LOWER FOR", g.never, remove: { id in g.never.removeAll { $0 == id } }) {
                Button("ADD THE APP IN FRONT") {
                    if let p = NSRunningApplication(processIdentifier: Gamer.lastFront), let id = p.bundleIdentifier, !g.never.contains(id) {
                        g.never.append(id); g.myGames.removeAll { $0 == id }
                    }
                }.buttonStyle(OutlineButtonStyle())
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("KEEP AT FULL SPEED").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.secondary)
                TextField("names, comma separated", text: $g.keep).textFieldStyle(.roundedBorder).font(.system(size: 11, design: .monospaced))
                Button("RESET") { g.keep = Gamer.defaultKeep }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
            }
        }
    }

    private func listRow<B: View>(_ title: String, _ items: [String], remove: @escaping (String) -> Void, @ViewBuilder add: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.secondary)
            if items.isEmpty { Text("none").font(.system(size: 10)).foregroundStyle(Theme.secondary) }
            ForEach(items, id: \.self) { id in
                HStack { Text(id).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text); Spacer()
                    Button("REMOVE") { remove(id) }.buttonStyle(OutlineButtonStyle(color: Theme.secondary)) }
            }
            add()
        }
    }
}
