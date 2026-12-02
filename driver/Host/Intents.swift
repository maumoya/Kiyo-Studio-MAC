// Shortcuts actions for Kiyo Studio. Each one goes through the same code as the kiyostudio:// links,
// so turning the camera ON still asks the person first.
import AppIntents
import AppKit

@MainActor private func run(_ path: String) -> String {
    guard let c = Controller.shared, let u = URL(string: "kiyostudio://" + path) else { return "Kiyo Studio is not ready" }
    return c.handle(url: u)
}

struct CameraOffIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn Kiyo camera off"
    static var description = IntentDescription("Apps see a black picture and the real camera closes.")
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: run("camera/off")) }
}

struct CameraOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn Kiyo camera on"
    static var description = IntentDescription("Asks you before the real camera turns back on.")
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: run("camera/on")) }
}

struct SwitchProfileIntent: AppIntent {
    static var title: LocalizedStringResource = "Switch Kiyo profile"
    @Parameter(title: "Profile") var name: String
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: run("profile/" + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name)))
    }
}

struct MirrorIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Kiyo mirror"
    @Parameter(title: "On") var on: Bool
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: run("mirror/" + (on ? "on" : "off"))) }
}

struct BlurIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Kiyo background blur"
    @Parameter(title: "On") var on: Bool
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: run("blur/" + (on ? "on" : "off"))) }
}

struct KiyoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CameraOffIntent(), phrases: ["Turn \(.applicationName) camera off"], shortTitle: "Camera off", systemImageName: "video.slash")
        AppShortcut(intent: CameraOnIntent(), phrases: ["Turn \(.applicationName) camera on"], shortTitle: "Camera on", systemImageName: "video")
    }
}
