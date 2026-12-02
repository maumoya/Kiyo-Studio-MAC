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
    var lut = ""            // colour LUT: "file-name?stamp" (.cube) in the shared folder, "" = off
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
    // Looks: an original character that follows mouth, eyes and brows; try-on; cosmetic skin view
    var character = "none"  // none, wizard, strongman, techsuit, fox, mechanic, bughero
    var tone = "none"       // none, porcelain, warm, olive, tan, deep, glow
    var hair = "none"       // none, buzz, bob, curls, long, afro, mohawk
    var hairColor = "brown" // black, brown, blonde, auburn, silver, teal, pink
    var outfit = "none"     // none, suit, hoodie, tee, sweater
    var skinView = "off"    // off, texture, even (cosmetic only, never a diagnosis)
    var quality = "best"    // best = 1080p, fast = 720p ("fast send")
    // Style extras
    var overlay = "none"    // frame drawn over the picture: none, neon, film, polaroid, gold, hearts
    var nudgeAt = 0.0       // time of the last nudge (seconds since 1970); the picture shakes for a moment after it
    var wave = true, clap = true, confetti = true
    var skinMetrics = false // ANALYSIS: cosmetic estimates of look age, texture, lines and redness (never a diagnosis)

    static let fixedScenes = ["studio", "grid", "sunset", "office"]
    static let dynamicScenes = ["aurora", "flow", "bokeh", "pulse"]
    static let lights = ["natural", "warm", "cool", "studio", "neon", "sunset", "noir", "vivid"]
    static let skins = ["none", "dog", "cat", "bunny", "shades", "crown"]
    static let characters = ["none", "wizard", "strongman", "techsuit", "fox", "mechanic", "bughero"]
    static let tones = ["none", "porcelain", "warm", "olive", "tan", "deep", "glow"]
    static let hairs = ["none", "buzz", "bob", "curls", "long", "afro", "mohawk"]
    static let hairColors = ["black", "brown", "blonde", "auburn", "silver", "teal", "pink"]
    static let outfits = ["none", "suit", "hoodie", "tee", "sweater"]
    static let skinViews = ["off", "texture", "even"]
    static let overlays = ["none", "neon", "film", "polaroid", "gold", "hearts"]

    /// True when a look needs the face tracked.
    var wantsLooks: Bool { character != "none" || tone != "none" || hair != "none" || outfit != "none" || skinView != "off" }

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

// MARK: raw camera format (shared by the TEST panel and the Kiyo Pro camera)

import AVFoundation

extension AVCaptureDevice {
    /// The largest uncompressed (YUY2) format that runs at 15 fps or more. Some USB2 webcams send damaged MJPEG at
    /// 720p, which macOS drops frame by frame (packetDropDataError); their raw formats arrive intact. nil = none.
    var rawFormat: AVCaptureDevice.Format? {
        let decoded = "com.apple.cmio.format_extension.decompressed_from_format_type" as CFString
        return formats.filter { f in
            CMFormatDescriptionGetExtension(f.formatDescription, extensionKey: decoded) == nil
                && (f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0) >= 15
        }.max { a, b in
            let x = CMVideoFormatDescriptionGetDimensions(a.formatDescription), y = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
            return Int(x.width) * Int(x.height) < Int(y.width) * Int(y.height)
        }
    }

    /// Films in `f` at its top frame rate. Returns true with the device still locked: on macOS the session resets
    /// the format to its preset at startRunning unless the lock is held, so unlock right after startRunning.
    func lockFormat(_ f: AVCaptureDevice.Format) -> Bool {
        guard (try? lockForConfiguration()) != nil else { return false }
        activeFormat = f
        if let r = f.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
            activeVideoMinFrameDuration = r.minFrameDuration
        }
        return true
    }
}
