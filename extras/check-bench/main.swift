// check-bench: measures the CHECK tab's analyzer on a camera feed (score, reasons, fps, CPU).
// Build and run: extras/check-bench/run.sh "Razer Kiyo" 40 on   |   ... "Kiyo Pro" 40 on wizard
// Frames stay in memory; nothing is saved or sent. "off" captures only, for the before number.
import Foundation
import AVFoundation
import CoreMediaIO

let args = CommandLine.arguments
let camName = args.count > 1 ? args[1] : "Razer Kiyo"
let seconds = args.count > 2 ? Double(args[2]) ?? 40 : 40
let analyze = args.count > 3 ? args[3] != "off" : true
let character = args.count > 4 ? args[4] : nil

// Kiyo Pro effect settings ('kfx ' on the virtual camera's stream), as the app sends them.
enum KFX {
    static let uid = "6B1E5C0A-4C5B-4C0E-9B0A-4B49594F0001"
    static func addr(_ sel: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(sel), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }
    static func ids(_ o: CMIOObjectID, _ sel: Int) -> [CMIOObjectID] {
        var a = addr(sel); var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(o, &a, 0, nil, &size) == 0, size > 0 else { return [] }
        var out = [CMIOObjectID](repeating: 0, count: Int(size) / 4); var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(o, &a, 0, nil, size, &used, &out) == 0 else { return [] }
        return out
    }
    static func stream() -> CMIOObjectID? {
        for d in ids(CMIOObjectID(kCMIOObjectSystemObject), kCMIOHardwarePropertyDevices) {
            var a = addr(kCMIODevicePropertyDeviceUID); var u: Unmanaged<CFString>?; var used: UInt32 = 0
            guard CMIOObjectGetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &used, &u) == 0,
                  u?.takeRetainedValue() as String? == uid else { continue }
            return ids(d, kCMIODevicePropertyStreams).first
        }
        return nil
    }
    static let sel = Int("kfx ".utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
    static func read() -> String? {
        guard let st = stream() else { return nil }
        var a = addr(sel); var v: Unmanaged<CFString>?; var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(st, &a, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &used, &v) == 0 else { return nil }
        return v?.takeRetainedValue() as String?
    }
    @discardableResult static func write(_ json: String) -> Bool {
        guard let st = stream() else { return false }
        var a = addr(sel); var cf: CFString = json as CFString
        return CMIOObjectSetPropertyData(st, &a, 0, nil, UInt32(MemoryLayout<CFString>.size), &cf) == 0
    }
}

final class Bench: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let analyzer = CheckAnalyzer()
    var frames = 0, analysed = 0, lastAnalysed = 0.0, start = 0.0
    var last = CheckResult()
    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        if start == 0 { start = t }
        frames += 1
        guard analyze, t - lastAnalysed >= 1 / 15.5 else { return }   // the CHECK tab asks for 15 fps
        lastAnalysed = t
        last = analyzer.process(pb, time: t); analysed += 1
    }
}

guard let dev = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .video, position: .unspecified)
    .devices.first(where: { $0.localizedName == camName }) else { print("no camera named \(camName)"); exit(1) }
var restore: String?
if let ch = character {
    guard let cur = KFX.read(), var j = (try? JSONSerialization.jsonObject(with: Data(cur.utf8))) as? [String: Any] else { print("Kiyo Pro settings not readable"); exit(1) }
    restore = cur; j["character"] = ch
    KFX.write(String(data: try! JSONSerialization.data(withJSONObject: j), encoding: .utf8)!)
}
let session = AVCaptureSession()
session.sessionPreset = .hd1280x720
session.addInput(try! AVCaptureDeviceInput(device: dev))
let out = AVCaptureVideoDataOutput()
out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
out.alwaysDiscardsLateVideoFrames = true
let bench = Bench()
let q = DispatchQueue(label: "bench")
out.setSampleBufferDelegate(bench, queue: q)
session.addOutput(out)
session.startRunning()
Thread.sleep(forTimeInterval: 3)              // warm-up, not measured
var cpu = ProcessCPU()
let f0 = q.sync { bench.frames }, a0 = q.sync { bench.analysed }
var trace: [Double] = []
let t0 = Date()
while Date().timeIntervalSince(t0) < seconds {
    Thread.sleep(forTimeInterval: 1)
    if let s = q.sync(execute: { bench.last.score }) { trace.append(s) }
}
let el = Date().timeIntervalSince(t0), cpuPct = cpu.percent()
session.stopRunning()
if let r = restore { KFX.write(r) }
let r = q.sync { bench.last }
var o: [String: Any] = ["camera": camName, "analyze": analyze, "character": character ?? "none", "seconds": Int(el),
                        "cpu_pct": (cpuPct * 10).rounded() / 10,
                        "camera_fps": (Double(q.sync { bench.frames } - f0) / el * 10).rounded() / 10,
                        "analysed_fps": (Double(q.sync { bench.analysed } - a0) / el * 10).rounded() / 10]
if analyze {
    o["score_final"] = r.score.map { ($0 * 10).rounded() / 10 } ?? NSNull()
    let tail = trace.suffix(max(1, trace.count / 2)).sorted()
    o["score_median_2nd_half"] = tail.isEmpty ? NSNull() : (tail[tail.count / 2] * 10).rounded() / 10
    o["faces"] = r.faces
    o["signals"] = r.signals.map { "\($0.id)=\($0.ready ? String(format: "%.2f", $0.suspicion) : "n/a") | \($0.detail)" }
}
print(String(data: try! JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
