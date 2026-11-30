// Effect settings shared by Kiyo Studio (the app) and the Kiyo Pro camera. They travel as JSON through
// a custom camera property, because the camera runs as a different system user than the app.
import Foundation

struct FXSettings: Codable, Equatable {
    // Picture (done in software, on top of the camera's own controls)
    var exposure = 0.0      // -1...1 EV
    var brightness = 0.0    // -0.3...0.3
    var contrast = 1.0      // 0.6...1.6
    var saturation = 1.0    // 0...2
    var vibrance = 0.0      // -1...1
    var warmth = 0.0        // -1...1 (cool ... warm)
    var tint = 0.0          // -1...1 (green ... magenta)
    var sharpen = 0.55      // 0...2
    var mirror = false
    var source = ""         // camera to film with, USB "vvvv:pppp" in hex; "" = the Razer Kiyo
    // Background: none, blur, fixed, dynamic, custom (your own picture or looping video)
    var bg = "none"
    var blur = 16.0         // 4...40
    var media = ""          // custom: "file-name?stamp" in /Users/Shared/KiyoDriver/
    var scene = "studio"    // fixed: studio, grid, sunset, office; dynamic: aurora, flow, bokeh, pulse
    // Framing and eyes
    var frame = false       // follow the main subject
    var frameZoom = 1.5     // 1...2.5
    var eyes = false        // eye contact (beta)
    var eyeStrength = 0.6   // 0...1
    // Lighting: natural, warm, cool, studio, neon, sunset, noir, vivid
    var light = "natural"
    // Fun: none, dog, cat, bunny, shades, crown
    var skin = "none"
    var hearts = true, thumbs = true, peace = true, rock = true, tears = true
    var debug = false       // draw the face box and the gesture name

    static let fixedScenes = ["studio", "grid", "sunset", "office"]
    static let dynamicScenes = ["aurora", "flow", "bokeh", "pulse"]
    static let lights = ["natural", "warm", "cool", "studio", "neon", "sunset", "noir", "vivid"]
    static let skins = ["none", "dog", "cat", "bunny", "shades", "crown"]

    init() {}

    /// Reads JSON; keys that are missing or unknown keep their default.
    static func decode(_ json: String) -> FXSettings {
        guard let d = json.data(using: .utf8),
              let inc = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let baseData = try? JSONEncoder().encode(FXSettings()),
              let base = (try? JSONSerialization.jsonObject(with: baseData)) as? [String: Any] else { return FXSettings() }
        let merged = base.merging(inc.filter { base[$0.key] != nil }) { $1 }
        guard let md = try? JSONSerialization.data(withJSONObject: merged),
              let s = try? JSONDecoder().decode(FXSettings.self, from: md) else { return FXSettings() }
        return s
    }

    var json: String {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        return (try? e.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

// The folder Kiyo Studio and the camera share for a custom background: the app group container
// both are entitled to (the group id comes from Info.plist, filled in at build time).
enum SharedMedia {
    static var folder: URL? {
        guard let g = Bundle.main.object(forInfoDictionaryKey: "KiyoAppGroup") as? String, !g.hasPrefix("$") else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: g)?.appendingPathComponent("Media", isDirectory: true)
    }
}
