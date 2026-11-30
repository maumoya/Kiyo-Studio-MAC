// Kiyo Studio plumbing: talks to the Kiyo Pro camera (effect settings and status), runs kiyoctl for the
// real camera's controls, shows the live picture, and keeps profiles with automatic backups.
// Frames are only shown on screen; nothing is recorded or sent anywhere.
import Foundation
import AppKit
import AVFoundation
import CoreMediaIO
import IOKit
import SwiftUI

let kiyoDeviceUID = "6B1E5C0A-4C5B-4C0E-9B0A-4B49594F0001"

private func fourcc(_ s: String) -> UInt32 { s.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }

/// The Kiyo Pro camera's custom properties: 'kfx ' (settings JSON) and 'kst ' (status JSON).
enum FXLink {
    private static func address(_ sel: String) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(fourcc(sel)),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func ids(_ obj: CMIOObjectID, _ sel: Int) -> [CMIOObjectID] {
        var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(sel),
                                          mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                          mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == 0, size > 0 else { return [] }
        var out = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(obj, &a, 0, nil, size, &used, &out) == 0 else { return [] }
        return out
    }

    /// The Kiyo Pro stream, if the camera is installed and turned on.
    static func stream() -> CMIOObjectID? {
        for dev in ids(CMIOObjectID(kCMIOObjectSystemObject), kCMIOHardwarePropertyDevices) {
            var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceUID),
                                              mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                              mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var uid: Unmanaged<CFString>?
            var used: UInt32 = 0
            let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard CMIOObjectGetPropertyData(dev, &a, 0, nil, size, &used, &uid) == 0,
                  let s = uid?.takeRetainedValue() as String?, s == kiyoDeviceUID else { continue }
            return ids(dev, kCMIODevicePropertyStreams).first
        }
        return nil
    }

    static func read(_ sel: String) -> String? {
        guard let st = stream() else { return nil }
        var a = address(sel)
        guard CMIOObjectHasProperty(st, &a) else { return nil }
        var v: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(st, &a, 0, nil, size, &used, &v) == 0 else { return nil }
        return v?.takeRetainedValue() as String?
    }

    @discardableResult
    static func write(_ json: String) -> Bool { set("kfx ", json) }

    /// Writes a string property of the Kiyo Pro stream ('kfx ', 'kpv ', 'kal ', 'kwp ').
    @discardableResult
    static func set(_ sel: String, _ value: String) -> Bool {
        guard let st = stream() else { return false }
        var a = address(sel)
        guard CMIOObjectHasProperty(st, &a) else { return false }
        var cf: CFString = value as CFString
        let size = UInt32(MemoryLayout<CFString>.size)
        return CMIOObjectSetPropertyData(st, &a, 0, nil, size, &cf) == 0
    }
}

/// Runs the bundled or installed kiyoctl.
enum Kiyoctl {
    static var path: String? {
        let candidates = [Bundle.main.resourcePath.map { $0 + "/kiyoctl" },
                          NSHomeDirectory() + "/.local/bin/kiyoctl", "/opt/homebrew/bin/kiyoctl", "/usr/local/bin/kiyoctl"]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @discardableResult
    static func run(_ args: [String]) -> (code: Int32, out: String) {
        guard let p = path else { return (127, "kiyoctl not found") }
        let t = Process(); t.executableURL = URL(fileURLWithPath: p); t.arguments = args
        let pipe = Pipe(); t.standardOutput = pipe; t.standardError = pipe
        do { try t.run() } catch { return (127, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        t.waitUntilExit()
        return (t.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    struct Control { var value: Int; var min: Int?; var max: Int?; var def: Int? }

    static func show() -> (camera: String, controls: [String: Control])? {
        let r = run(["show", "--json"])
        guard r.code == 0, let d = r.out.data(using: .utf8),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let c = j["controls"] as? [String: [String: Any]] else { return nil }
        var out: [String: Control] = [:]
        for (k, v) in c {
            guard let val = v["value"] as? Int else { continue }
            out[k] = Control(value: val, min: v["min"] as? Int, max: v["max"] as? Int, def: v["default"] as? Int)
        }
        return (j["camera"] as? String ?? "Camera", out)
    }

    /// Cameras that are plugged in, with a note on what kiyoctl can do for each.
    static func cameras() -> [(name: String, id: String, note: String, supported: Bool)] {
        run(["list"]).out.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3 else { return nil }
            let id = String(parts[1]), name = parts[2...].joined(separator: " ")
            if id.hasPrefix("1532:") {
                return (name, id, "Razer Kiyo family: every control, focus fixes, straight-lens check", true)
            }
            return (name, id, "Other UVC webcam: basic controls may work; Kiyo focus fixes do not apply", false)
        }
    }
}

/// Firmware revision (USB bcdDevice) of the plugged-in Razer Kiyo, read from the USB registry.
func kiyoFirmware() -> String? {
    guard let match = IOServiceMatching("IOUSBHostDevice") else { return nil }
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(it) }
    while case let s = IOIteratorNext(it), s != 0 {
        defer { IOObjectRelease(s) }
        func num(_ k: String) -> Int? {
            IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
        }
        if num("idVendor") == 0x1532, let bcd = num("bcdDevice") {
            return String(format: "%x.%02x", bcd >> 8, bcd & 0xff)
        }
    }
    return nil
}

/// Live picture from the Kiyo Pro camera, so the preview shows every effect exactly as apps get it.
final class CamPreview: NSObject, ObservableObject {
    let session = AVCaptureSession()
    @Published var running = false
    @Published var deviceName = ""
    private let q = DispatchQueue(label: "studio.preview")

    func start() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { ok in if ok { self.start() } }
            return
        }
        q.async {
            let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video,
                                                       position: .unspecified).devices
            let dev = all.first { $0.uniqueID == kiyoDeviceUID } ?? all.first { $0.localizedName == "Kiyo Pro" }
            guard let dev, let input = try? AVCaptureDeviceInput(device: dev) else {
                DispatchQueue.main.async { self.running = false; self.deviceName = "" }
                return
            }
            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }
            if self.session.canAddInput(input) { self.session.addInput(input) }
            self.session.commitConfiguration()
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { self.running = self.session.isRunning; self.deviceName = dev.localizedName }
        }
    }

    func stop() { q.async { self.session.stopRunning(); DispatchQueue.main.async { self.running = false } } }
}

struct PreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView(); v.wantsLayer = true
        let l = AVCaptureVideoPreviewLayer(session: session)
        l.videoGravity = .resizeAspect
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer = l
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// Profiles: camera controls (a kiyoctl file) plus effects (JSON), in Application Support.
/// Every save first copies the old version into backups/, so nothing is ever lost.
enum Profiles {
    static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kiyo Studio/profiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static var backups: URL {
        let d = dir.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".fx.json") }.map { String($0.dropLast(8)) }.sorted()
    }

    static func backup(_ name: String) {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        for ext in [".fx.json", ".kiyoctl"] {
            let src = dir.appendingPathComponent(name + ext)
            if fm.fileExists(atPath: src.path) {
                try? fm.copyItem(at: src, to: backups.appendingPathComponent("\(name)-\(stamp)\(ext)"))
            }
        }
        // Keep the newest 50 backups.
        let all = ((try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in all.dropFirst(100) { try? fm.removeItem(at: old) }
    }

    static func save(_ name: String, fx: FXSettings) {
        backup(name)
        try? fx.json.write(to: dir.appendingPathComponent(name + ".fx.json"), atomically: true, encoding: .utf8)
        Kiyoctl.run(["save", dir.appendingPathComponent(name + ".kiyoctl").path])
        if name == "Default" { Kiyoctl.run(["save"]) }   // ~/.kiyoctl, used on plug and wake
    }

    static func load(_ name: String) -> FXSettings? {
        let hw = dir.appendingPathComponent(name + ".kiyoctl").path
        if FileManager.default.fileExists(atPath: hw) { Kiyoctl.run(["load", hw]) }
        guard let s = try? String(contentsOf: dir.appendingPathComponent(name + ".fx.json"), encoding: .utf8) else { return nil }
        return FXSettings.decode(s)
    }
}
