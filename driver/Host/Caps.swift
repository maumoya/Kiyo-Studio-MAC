// Kiyo Studio 0.4 capability scan: asks the real camera what it can do, so the app shows only controls
// that exist. Reads AVFoundation formats and kiyoctl's UVC control list; never opens a picture.
import Foundation
import AVFoundation

struct CamCap: Identifiable {
    let id: String          // short key
    let name: String
    let detail: String
    let present: Bool
}

enum Caps {
    /// The physical Razer Kiyo (the real camera, not the Kiyo Pro virtual one).
    static func physical() -> AVCaptureDevice? {
        let d = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera],
                                                 mediaType: .video, position: .unspecified).devices
        return d.first { $0.uniqueID != kiyoDeviceUID && $0.localizedName.lowercased().contains("kiyo") }
            ?? d.first { $0.uniqueID != kiyoDeviceUID }
    }

    static func scan() -> (camera: String, caps: [CamCap]) {
        guard let dev = physical() else { return ("No camera", []) }
        var out: [CamCap] = []
        // Resolutions and frame rates the camera really offers.
        var best: [String: Double] = [:]
        for f in dev.formats {
            let dm = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let key = "\(dm.width)x\(dm.height)"
            let fps = f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            best[key] = max(best[key] ?? 0, fps)
        }
        let sizes = best.sorted { a, b in
            let w = { (s: String) in Int(s.split(separator: "x")[0]) ?? 0 }
            return w(a.key) > w(b.key)
        }.prefix(4).map { "\($0.key) @ \(Int($0.value))" }
        out.append(CamCap(id: "fps", name: "Frame rate", detail: sizes.joined(separator: " · "), present: !sizes.isEmpty))
        out.append(CamCap(id: "quality", name: "Quality presets", detail: "Fast · 720p, Best · 1080p",
                          present: best.keys.contains("1920x1080") || best.keys.contains("1280x720")))
        // macOS offers no depth data for USB webcams; a second lens would show up as a second video device.
        out.append(CamCap(id: "depth", name: "Depth / dual lens", detail: "Single lens", present: false))
        out.append(CamCap(id: "centerstage", name: "Center Stage (macOS)", detail: "System framing",
                          present: dev.formats.contains { $0.isCenterStageSupported }))
        out.append(CamCap(id: "portrait", name: "Portrait (macOS)", detail: "System background blur",
                          present: dev.formats.contains { $0.isPortraitEffectSupported }))
        // Microphone on the same USB device.
        let mics = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
        let mic = mics.first { $0.localizedName.lowercased().contains("kiyo") }
        out.append(CamCap(id: "mic", name: "Microphone", detail: mic?.localizedName ?? "None on the camera", present: mic != nil))
        // Hardware controls kiyoctl reads over UVC.
        let ctl = Kiyoctl.show()?.controls ?? [:]
        func has(_ k: String) -> Bool { ctl[k] != nil }
        out.append(CamCap(id: "zoom", name: "Zoom", detail: "UVC zoom", present: has("zoom-abs")))
        out.append(CamCap(id: "pantilt", name: "Pan / tilt", detail: "UVC pan-tilt",
                          present: has("pan-tilt-abs") || has("pan-abs") || has("tilt-abs")))
        out.append(CamCap(id: "focus", name: "Focus", detail: "Auto and manual", present: has("focus-abs")))
        // Not offered by the camera over USB: shown as such, never as a fake control.
        let led = has("led") || has("light")
        out.append(CamCap(id: "light", name: "Ring light", detail: led ? "UVC light control" : "On/off in FLASH, level on the dial", present: true))
        out.append(CamCap(id: "privacy", name: "Privacy light", detail: "Hardware, on while streaming", present: false))
        out.append(CamCap(id: "gyro", name: "Gyro", detail: "Not exposed", present: false))
        out.append(CamCap(id: "stabilize", name: "Stabilization", detail: "Not exposed", present: false))
        let isKiyo = dev.localizedName.lowercased().contains("kiyo")
        return (isKiyo ? dev.localizedName : "\(dev.localizedName) (not a Kiyo)", out)
    }
}
