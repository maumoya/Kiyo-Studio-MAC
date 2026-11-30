import SwiftUI

/// One free background from a public gallery.
struct GalleryItem: Identifiable, Hashable {
    let name: String
    let thumb: URL
    let full: URL
    var id: String { full.absoluteString }
}

/// Free background galleries read at runtime from their public pages (nothing is bundled).
/// Zoom: picture links on zoom.com/gallery/backgrounds are signed and expire, so they are read fresh each time.
/// Microsoft: the Teams gallery page lists each picture's thumbnail and full-size file.
final class Gallery: ObservableObject {
    struct Source { let name, page, credit: String }
    static let sources = [
        Source(name: "Zoom", page: "https://www.zoom.com/gallery/backgrounds",
               credit: "Picture from the Zoom background gallery (zoom.com)"),
        Source(name: "Microsoft", page: "https://adoption.microsoft.com/en-us/microsoft-teams/custom-backgrounds-gallery/",
               credit: "Picture from the Microsoft Teams backgrounds gallery (adoption.microsoft.com)"),
    ]
    @Published var source = "Zoom"
    @Published var items: [GalleryItem] = []
    @Published var busy = false
    @Published var note = ""
    private var cache: [String: [GalleryItem]] = [:]
    private var loadedAt: [String: Date] = [:]

    var credit: String { Gallery.sources.first { $0.name == source }?.credit ?? "" }

    func load(_ name: String) {
        source = name
        // Zoom links expire after about an hour, so keep them 30 minutes at most.
        if let c = cache[name], let t = loadedAt[name], Date().timeIntervalSince(t) < 1800 { items = c; note = ""; return }
        guard let s = Gallery.sources.first(where: { $0.name == name }), let url = URL(string: s.page) else { return }
        busy = true; items = []; note = "Loading \(name) gallery…"
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (Macintosh) KiyoStudio", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { d, resp, _ in
            let html = d.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let found = name == "Zoom" ? Gallery.parseZoom(html) : Gallery.parseMicrosoft(html)
            DispatchQueue.main.async {
                self.busy = false
                guard self.source == name else { return }
                self.items = found
                self.note = found.isEmpty ? "Could not read the \(name) gallery right now. Use OPEN PAGE instead." : ""
                if !found.isEmpty { self.cache[name] = found; self.loadedAt[name] = Date() }
            }
        }.resume()
    }

    /// `<img alt="Name" … src="https://file-paa.zoom.us/file/…">`
    static func parseZoom(_ html: String) -> [GalleryItem] {
        guard let re = try? NSRegularExpression(pattern: #"<img[^>]*?alt="([^"]*)"[^>]*?src="(https://file-paa\.zoom\.us/file/[^"]+)""#) else { return [] }
        var seen = Set<String>(), out: [GalleryItem] = []
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let name = unescape(ns.substring(with: m.range(at: 1)))
            let link = unescape(ns.substring(with: m.range(at: 2)))
            guard let u = URL(string: link), u.host == "file-paa.zoom.us" else { continue }
            let key = u.path
            if seen.insert(key).inserted { out.append(GalleryItem(name: name.isEmpty ? "Zoom background" : name, thumb: u, full: u)) }
        }
        return out
    }

    /// `name: '…', … thumb: `${BG}/…`, full: `${BG}/…``
    static func parseMicrosoft(_ html: String) -> [GalleryItem] {
        let base = "https://adoption.microsoft.com/files/microsoft-teams/custom-backgrounds-gallery"
        guard let re = try? NSRegularExpression(pattern: #"name:\s*(['"])(.*?)\1,.*?thumb:\s*`\$\{BG\}([^`]*)`,\s*full:\s*`\$\{BG\}([^`]*)`"#,
                                                options: [.dotMatchesLineSeparators]) else { return [] }
        var seen = Set<String>(), out: [GalleryItem] = []
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 2)).replacingOccurrences(of: "\\'", with: "'")
            let thumbPath = ns.substring(with: m.range(at: 3)), fullPath = ns.substring(with: m.range(at: 4))
            guard !thumbPath.contains(".."), !fullPath.contains(".."),
                  let t = URL(string: base + (thumbPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")),
                  let f = URL(string: base + (fullPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")),
                  f.host == "adoption.microsoft.com" else { continue }
            if seen.insert(f.absoluteString).inserted { out.append(GalleryItem(name: name, thumb: t, full: f)) }
        }
        return out
    }

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "\\u0026", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}

/// Grid of gallery pictures; a click downloads the full picture and makes it your background.
struct GalleryView: View {
    @ObservedObject var g: Gallery
    var busy: Bool
    var apply: (GalleryItem, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Gallery.sources, id: \.name) { s in
                    Button(s.name.uppercased()) { g.load(s.name) }
                        .buttonStyle(OutlineButtonStyle(color: g.source == s.name ? Theme.neon : Theme.secondary))
                }
                Spacer()
                Button("OPEN PAGE") {
                    if let p = Gallery.sources.first(where: { $0.name == g.source }), let u = URL(string: p.page) { NSWorkspace.shared.open(u) }
                }.buttonStyle(OutlineButtonStyle(color: Theme.secondary))
            }
            if !g.note.isEmpty { Text(g.note).font(.system(size: 10)).foregroundStyle(Theme.secondary) }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(g.items) { it in
                        Button { apply(it, g.credit) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                AsyncImage(url: it.thumb) { img in img.resizable().aspectRatio(16 / 9, contentMode: .fill) }
                                    placeholder: { Color.black.opacity(0.4) }
                                    .frame(height: 56).clipped().clipShape(RoundedRectangle(cornerRadius: 4))
                                Text(it.name).font(.system(size: 9)).foregroundStyle(Theme.secondary).lineLimit(1)
                            }
                        }.buttonStyle(.plain).disabled(busy).help(it.name)
                    }
                }
            }.frame(height: 220)
            Text(g.credit).font(.system(size: 9)).foregroundStyle(Theme.secondary)
        }
        .onAppear { if g.items.isEmpty && !g.busy { g.load(g.source) } }
    }
}
