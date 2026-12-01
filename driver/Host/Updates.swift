import SwiftUI

/// Daily update check. At most one GET a day to GitHub's public releases API, only while the
/// switch is on (on by default, off in the APP tab). It sends nothing about you or your camera.
enum Updates {
    static let api = URL(string: "https://api.github.com/repos/maumoya/Kiyo-Studio-MAC/releases/latest")!
    static let page = URL(string: "https://github.com/maumoya/Kiyo-Studio-MAC/releases/latest")!
    static let autoKey = "updates.daily", lastKey = "updates.lastCheck", skipKey = "updates.skipped"
    static let day: TimeInterval = 24 * 60 * 60
    static var timer: Timer?

    static var auto: Bool { UserDefaults.standard.object(forKey: autoKey) as? Bool ?? true }

    /// True when the last check is a day old or there was none.
    static func due(now: Date = Date(), last: Date?) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= day || now < last
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        !a.isEmpty && a.compare(b, options: .numeric) == .orderedDescending
    }

    /// Version ("0.4.1") and up to six note lines from a releases/latest reply.
    static func parse(_ data: Data) -> (version: String, notes: [String])? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = j["tag_name"] as? String else { return nil }
        let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard version.first?.isNumber == true else { return nil }
        let notes = (j["body"] as? String ?? "").split(separator: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-* \r")) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        return (version, Array(notes.prefix(6)))
    }

    static func fetch(_ done: @escaping ((version: String, notes: [String])?) -> Void) {
        var req = URLRequest(url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { d, _, _ in done(d.flatMap(parse)) }.resume()
    }
}

extension StudioModel {
    /// Checks now if a day has passed, then looks again every hour (cheap: no request unless due).
    func startDailyUpdateCheck() {
        dailyUpdateCheck()
        Updates.timer?.invalidate()
        Updates.timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            self?.dailyUpdateCheck()
        }
    }

    func dailyUpdateCheck() {
        let d = UserDefaults.standard
        guard Updates.auto, Updates.due(last: d.object(forKey: Updates.lastKey) as? Date) else { return }
        Updates.fetch { r in
            DispatchQueue.main.async {
                guard let r else { return }   // offline: try again next hour
                d.set(Date(), forKey: Updates.lastKey)
                self.latest = r.version
                self.latestNotes = r.notes
            }
        }
    }
}

/// Banner under the top bar when a newer release is out. LATER hides it until the next version.
struct UpdateBanner: View {
    @ObservedObject var m: StudioModel
    @AppStorage(Updates.skipKey) var skipped = ""

    var body: some View {
        if Updates.isNewer(m.latest, than: m.appVersion) && m.latest != skipped {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.neon)
                Text("Kiyo Studio \(m.latest) is out (you have \(m.appVersion))")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text)
                if let first = m.latestNotes.first {
                    Text(first).font(.system(size: 10)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer()
                Button("GET IT") { NSWorkspace.shared.open(Updates.page) }.buttonStyle(OutlineButtonStyle())
                Button("LATER") { skipped = m.latest }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.raised)
        }
    }
}

/// APP tab switch for the daily check.
struct UpdateToggle: View {
    @ObservedObject var m: StudioModel
    @AppStorage(Updates.autoKey) var on = true

    var body: some View {
        ToggleRow(title: "Check for updates daily",
                  subtitle: "One request a day to GitHub; nothing about you is sent",
                  isOn: Binding(get: { on }, set: { on = $0; if $0 { m.dailyUpdateCheck() } }))
    }
}
