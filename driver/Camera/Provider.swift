import Foundation
import CoreMediaIO
import AVFoundation
import CoreImage

/// 0.4 Guard G7: checked once, at the first frame. See Shared/SelfCheck.swift.
let signatureOK: Bool = {
    let r = SelfCheck.checkSelf()
    klog.notice("signature self-check: \(r.ok ? "ok" : r.detail, privacy: .public)")
    return r.ok
}()
import IOKit.audio
import os.log

let kWidth: Int32 = 1920
let kHeight: Int32 = 1080
let kFPS: Int32 = 30
let klog = Logger(subsystem: "io.github.kiyoctl.KiyoDriver.Camera", category: "camera")

/// Reads frames from the real Kiyo (USB vendor 0x1532).
final class Grabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "kiyo.grab")
    var onFrame: ((CVPixelBuffer) -> Void)?
    private var observing = false
    private var frames = 0

    /// Camera picked in Kiyo Studio: "uid:<AVCaptureDevice uniqueID>" (any camera: USB, built-in, Continuity),
    /// or the older USB "vvvv:pppp" in hex; "" = the Razer Kiyo. A picked camera that is gone falls back to the Kiyo.
    private var source = ""
    /// Kill switch: while true the real camera is never opened, so its light stays off.
    private var blocked = false

    func block(_ on: Bool) {
        queue.async {
            self.blocked = on
            if on, self.session.isRunning { self.session.stopRunning() }
        }
    }

    /// "best" films at 1080p, "fast" at 720p (lighter on USB, CPU and the network).
    private var quality = "best"
    /// True while an app watches Kiyo Pro, so a plug or unplug can re-pick the camera.
    private var wanted = false
    private var using = ""
    /// Camera IDs that sent no frame in their default (MJPEG) format: film them raw (YUY2) instead.
    private var raw = Set<String>()

    /// Films with another camera or quality: restarts the session if it is running.
    func use(_ s: String, quality q: String = "best") {
        queue.async {
            guard s != self.source || q != self.quality else { return }
            self.source = s; self.quality = q
            klog.notice("source -> \(s.isEmpty ? "kiyo" : s, privacy: .public) quality=\(q, privacy: .public)")
            if self.session.isRunning { self.session.stopRunning(); self.restart() }
        }
    }

    private func restart() { start() }

    /// Every physical camera, never our own Kiyo Pro (that would film itself in a loop).
    static func physical() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
            // By our device ID, not by name: a real "Razer Kiyo Pro" must stay pickable as a Source.
            .filter { $0.uniqueID != "6B1E5C0A-4C5B-4C0E-9B0A-4B49594F0001" && $0.modelID != "Kiyo Pro" }
    }

    private func kiyo() -> AVCaptureDevice? {
        let found = Grabber.physical()
        if source.hasPrefix("uid:"), let d = found.first(where: { "uid:" + $0.uniqueID == source }) { return d }
        let parts = source.split(separator: ":").compactMap { Int($0, radix: 16) }
        if parts.count == 2,
           let d = found.first(where: { $0.modelID.contains("VendorID_\(parts[0]) ") && $0.modelID.hasSuffix("ProductID_\(parts[1])") }) {
            return d
        }
        return found.first { $0.modelID.contains("VendorID_5426") } ?? found.first
    }

    /// Plug or unplug: if the camera we should film with changed, switch to it (or back to the Kiyo).
    private func watchPlugs() {
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.queue.asyncAfter(deadline: .now() + 0.5) {
                    guard self.wanted, self.kiyo()?.uniqueID != self.using else { return }
                    klog.notice("camera plugged/unplugged: re-picking the source")
                    if self.session.isRunning { self.session.stopRunning() }
                    self.restart()
                }
            }
        }
    }

    func start() {
        queue.async {
            self.wanted = true
            guard !self.session.isRunning, !self.blocked else { return }
            let auth = AVCaptureDevice.authorizationStatus(for: .video).rawValue
            let all = Grabber.physical()
            klog.notice("grab start: auth=\(auth) devices=\(all.map { $0.localizedName + "|" + $0.modelID }.joined(separator: ";"), privacy: .public)")
            guard let cam = self.kiyo() else { klog.error("no camera found"); self.using = ""; return }
            self.using = cam.uniqueID
            let input: AVCaptureDeviceInput
            do { input = try AVCaptureDeviceInput(device: cam) } catch {
                klog.error("Kiyo input failed: \(String(describing: error), privacy: .public)"); return
            }
            if !self.observing {
                self.observing = true
                self.watchPlugs()
                NotificationCenter.default.addObserver(forName: .AVCaptureSessionRuntimeError, object: self.session, queue: nil) { n in
                    klog.error("session runtime error: \(String(describing: n.userInfo), privacy: .public)")
                }
            }
            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }
            self.session.sessionPreset = .high   // a 1080p preset left from the last camera would block a smaller one
            self.session.outputs.forEach { self.session.removeOutput($0) }
            if self.session.canAddInput(input) { self.session.addInput(input) }
            var locked = false
            if self.raw.contains(cam.uniqueID), let f = cam.rawFormat {
                locked = cam.lockFormat(f)
            } else {
                // After the input, so a camera without 1080p (or 720p) takes its best size instead.
                let preset: AVCaptureSession.Preset = self.quality == "fast" ? .hd1280x720 : .hd1920x1080
                self.session.sessionPreset = self.session.canSetSessionPreset(preset) ? preset : .high
            }
            let out = AVCaptureVideoDataOutput()
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: self.queue)
            if self.session.canAddOutput(out) { self.session.addOutput(out) }
            self.session.commitConfiguration()
            self.session.startRunning()
            if locked { cam.unlockForConfiguration() }
            klog.notice("session running=\(self.session.isRunning) inputs=\(self.session.inputs.count) outputs=\(self.session.outputs.count)")
            // No frame in 3 s: the camera may send only damaged MJPEG. Retry once with its raw format.
            let seen = self.frames, id = cam.uniqueID
            self.queue.asyncAfter(deadline: .now() + 3) {
                guard self.wanted, self.using == id, self.frames == seen, !self.raw.contains(id), cam.rawFormat != nil else { return }
                klog.notice("no frames from \(cam.localizedName, privacy: .public): retrying raw")
                self.raw.insert(id)
                if self.session.isRunning { self.session.stopRunning() }
                self.restart()
            }
        }
    }

    func stop() { queue.async { self.wanted = false; if self.session.isRunning { self.session.stopRunning() } } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        frames += 1
        if frames == 1 || frames % 150 == 0 { klog.notice("captured frames=\(self.frames)") }
        if let pb = CMSampleBufferGetImageBuffer(sampleBuffer) { onFrame?(pb) }
    }
}

final class DeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var streamSource: StreamSource!
    private var clients = 0
    private let grabber = Grabber()
    let fx = FXEngine()
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var formatDesc: CMFormatDescription!
    private var pool: CVPixelBufferPool!
    private var lastFrame = Date.distantPast
    private var lastStatus = Date.distantPast
    private var idleTimer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "kiyo.idle")
    /// Kill switch. Kept in this extension's own (sandboxed) defaults, so it survives a restart.
    private(set) var privacy = UserDefaults.standard.bool(forKey: "privacy")
    private lazy var offFrame: CIImage = {
        let r = CGRect(x: 0, y: 0, width: Int(kWidth), height: Int(kHeight))
        var img = CIImage(color: .black).cropped(to: r)
        if let t = CIFilter(name: "CITextImageGenerator",
                            parameters: ["inputText": "Camera off", "inputFontSize": 44, "inputScaleFactor": 1.0])?.outputImage {
            let tinted = t.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.45, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.45, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.5, w: 0)])
            img = tinted.transformed(by: CGAffineTransform(translationX: r.midX - t.extent.width / 2,
                                                           y: r.midY - t.extent.height / 2)).composited(over: img)
        }
        return img.cropped(to: r)
    }()

    init(localizedName: String) {
        super.init()
        device = CMIOExtensionDevice(localizedName: localizedName,
                                     deviceID: UUID(uuidString: "6B1E5C0A-4C5B-4C0E-9B0A-4B49594F0001")!,
                                     legacyDeviceID: nil, source: self)
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCVPixelFormatType_32BGRA,
                                       width: kWidth, height: kHeight, extensions: nil,
                                       formatDescriptionOut: &formatDesc)
        let attrs: [String: Any] = [kCVPixelBufferWidthKey as String: kWidth,
                                    kCVPixelBufferHeightKey as String: kHeight,
                                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        let frame = CMTime(value: 1, timescale: kFPS)
        let format = CMIOExtensionStreamFormat(formatDescription: formatDesc, maxFrameDuration: frame,
                                               minFrameDuration: frame, validFrameDurations: nil)
        streamSource = StreamSource(localizedName: "Kiyo Pro",
                                    streamID: UUID(uuidString: "6B1E5C0A-4C5B-4C0E-9B0A-4B49594F0002")!,
                                    streamFormat: format, device: device)
        do { try device.addStream(streamSource.stream) } catch { fatalError("addStream: \(error)") }
        streamSource.fx = fx
        grabber.onFrame = { [weak self] pb in self?.publish(pb) }
        grabber.block(privacy)
        grabber.use(fx.source, quality: fx.quality)
        fx.onSource = { [weak self] s, q in self?.grabber.use(s, quality: q) }
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let p = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) { p.transportType = kIOAudioDeviceTransportTypeVirtual }
        if properties.contains(.deviceModel) { p.model = "Kiyo Pro" }
        return p
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}

    /// Clean one frame (fit to 1080p, restore edge detail) and hand it to the apps that are watching.
    private func publish(_ pb: CVPixelBuffer) {
        if privacy { return }   // a frame already in flight when the kill switch went on is dropped
        lastFrame = Date()
        var img = CIImage(cvPixelBuffer: pb)
        let e = img.extent
        if e.width != CGFloat(kWidth) || e.height != CGFloat(kHeight) {
            img = img.transformed(by: CGAffineTransform(scaleX: CGFloat(kWidth) / e.width,
                                                        y: CGFloat(kHeight) / e.height))
        }
        send(signatureOK ? fx.process(pb, img) : img)   // a tampered copy sends the plain picture, no effects
        // CMIO caches property values, so push the live status (fps, faces, gesture) once a second.
        if lastFrame.timeIntervalSince(lastStatus) >= 1 {
            lastStatus = lastFrame
            streamSource.stream.notifyPropertiesChanged(
                [StreamSource.statusProp: CMIOExtensionPropertyState(value: fx.statusJSON as NSString as AnyObject)])
        }
    }

    private var sent = 0
    private func send(_ img: CIImage) {
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out) == kCVReturnSuccess,
              let pb = out else { klog.error("no pixel buffer"); return }
        sent += 1
        if sent == 1 || sent % 150 == 0 { klog.notice("sent frames=\(self.sent)") }
        ci.render(img, to: pb, bounds: CGRect(x: 0, y: 0, width: Int(kWidth), height: Int(kHeight)),
                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: kFPS),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        // The description must match this exact buffer (rendering adds colour tags), so build it per frame.
        var desc: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                     formatDescriptionOut: &desc)
        var sb: CMSampleBuffer?
        let st = CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, dataReady: true,
                                                    makeDataReadyCallback: nil, refcon: nil,
                                                    formatDescription: desc ?? formatDesc, sampleTiming: &timing,
                                                    sampleBufferOut: &sb)
        if sent == 1 || sent % 150 == 0 {
            let fixed = CMVideoFormatDescriptionMatchesImageBuffer(formatDesc, imageBuffer: pb)
            klog.notice("sample status=\(st) fixedDescMatches=\(fixed) made=\(sb != nil)")
        }
        if let sb = sb {
            streamSource.stream.send(sb, discontinuity: [],
                                     hostTimeInNanoseconds: UInt64(timing.presentationTimeStamp.seconds * 1e9))
        }
    }

    func startStreaming() {
        clients += 1
        klog.notice("startStreaming clients=\(self.clients)")
        guard clients == 1 else { return }
        if !privacy { grabber.start() }
        // While the Kiyo is unplugged or still starting, send a dark frame so apps do not freeze.
        let t = DispatchSource.makeTimerSource(queue: timerQueue)
        t.schedule(deadline: .now() + (privacy ? 0.01 : 1), repeating: 0.2)
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            if self.privacy {
                self.send(self.offFrame)
            } else if Date().timeIntervalSince(self.lastFrame) > 1 {
                self.grabber.start()
                self.send(CIImage(color: CIColor(red: 0.05, green: 0.05, blue: 0.07))
                    .cropped(to: CGRect(x: 0, y: 0, width: Int(kWidth), height: Int(kHeight))))
            }
        }
        t.resume(); idleTimer = t
    }

    /// Kill switch on: stop the real camera and send the "Camera off" frame at once. Off: film again.
    func setPrivacy(_ on: Bool) {
        timerQueue.async {
            guard on != self.privacy else { return }
            self.privacy = on
            UserDefaults.standard.set(on, forKey: "privacy")
            klog.notice("privacy -> \(on ? "on" : "off", privacy: .public)")
            self.grabber.block(on)
            if on { if self.clients > 0 { self.send(self.offFrame) } } else if self.clients > 0 { self.grabber.start() }
            self.streamSource.stream.notifyPropertiesChanged(
                [StreamSource.privacyProp: CMIOExtensionPropertyState<AnyObject>(value: (on ? "on" : "off") as NSString)])
        }
    }

    func stopStreaming() {
        clients = max(0, clients - 1)
        guard clients == 0 else { return }
        idleTimer?.cancel(); idleTimer = nil
        grabber.stop()
    }
}

final class StreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let device: CMIOExtensionDevice
    private let streamFormat: CMIOExtensionStreamFormat

    init(localizedName: String, streamID: UUID, streamFormat: CMIOExtensionStreamFormat, device: CMIOExtensionDevice) {
        self.device = device
        self.streamFormat = streamFormat
        super.init()
        stream = CMIOExtensionStream(localizedName: localizedName, streamID: streamID, direction: .source,
                                     clockType: .hostTime, source: self)
    }

    var formats: [CMIOExtensionStreamFormat] { [streamFormat] }
    var activeFormatIndex: Int = 0
    weak var fx: FXEngine?
    /// Effect settings as JSON (read and write) and live effect status (read only), for Kiyo Studio.
    static let fxProp = CMIOExtensionProperty(rawValue: "4cc_kfx _glob_0000")
    static let statusProp = CMIOExtensionProperty(rawValue: "4cc_kst _glob_0000")
    /// Kill switch, "on" or "off" (read and write), for Kiyo Studio and `kiyoctl privacy`.
    static let privacyProp = CMIOExtensionProperty(rawValue: "4cc_kpv _glob_0000")
    /// Allow-list: code-signing IDs that may use this camera, comma-separated (read and write). Empty: every app may.
    static let allowProp = CMIOExtensionProperty(rawValue: "4cc_kal _glob_0000")
    /// The last app the allow-list turned away, "<count> <signing id>" (read only), for `kiyoctl guard` and `allow`.
    static let deniedProp = CMIOExtensionProperty(rawValue: "4cc_kdn _glob_0000")
    /// Write only, "wipe": erase everything this camera saved (kill switch, allow-list, effects) before an uninstall.
    static let wipeProp = CMIOExtensionProperty(rawValue: "4cc_kwp _glob_0000")
    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration, StreamSource.fxProp, StreamSource.statusProp, StreamSource.privacyProp,
         StreamSource.allowProp, StreamSource.deniedProp, StreamSource.wipeProp]
    }

    private let lock = NSLock()
    /// Kept in this extension's own (sandboxed) defaults, so it survives a restart.
    private var allow = StreamSource.parse(UserDefaults.standard.string(forKey: "allow") ?? "")
    private var denied = ""
    private var deniedCount = 0

    static func parse(_ list: String) -> [String] {
        list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// "com.google.Chrome" also covers its helpers ("com.google.Chrome.helper"). Kiyo Studio is always allowed.
    static func allowed(_ id: String, _ list: [String]) -> Bool {
        let own = (Bundle.main.bundleIdentifier ?? "").split(separator: ".").dropLast().joined(separator: ".")
        return (list + (own.isEmpty ? [] : [own])).contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    private func state(_ v: String, readOnly: Bool) -> CMIOExtensionPropertyState<AnyObject> {
        CMIOExtensionPropertyState(value: v as NSString,
            attributes: CMIOExtensionPropertyAttributes(minValue: nil, maxValue: nil, validValues: nil, readOnly: readOnly))
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let p = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { p.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { p.frameDuration = CMTime(value: 1, timescale: kFPS) }
        if properties.contains(StreamSource.fxProp) {
            p.setPropertyState(CMIOExtensionPropertyState(value: (fx?.settingsJSON ?? "{}") as NSString,
                attributes: CMIOExtensionPropertyAttributes(minValue: nil, maxValue: nil, validValues: nil, readOnly: false)),
                forProperty: StreamSource.fxProp)
        }
        if properties.contains(StreamSource.statusProp) {
            p.setPropertyState(CMIOExtensionPropertyState(value: (fx?.statusJSON ?? "{}") as NSString,
                attributes: CMIOExtensionPropertyAttributes(minValue: nil, maxValue: nil, validValues: nil, readOnly: true)),
                forProperty: StreamSource.statusProp)
        }
        if properties.contains(StreamSource.privacyProp) {
            let on = (device.source as? DeviceSource)?.privacy ?? false
            p.setPropertyState(CMIOExtensionPropertyState(value: (on ? "on" : "off") as NSString,
                attributes: CMIOExtensionPropertyAttributes(minValue: nil, maxValue: nil, validValues: nil, readOnly: false)),
                forProperty: StreamSource.privacyProp)
        }
        lock.lock(); let list = allow.joined(separator: ","), last = denied; lock.unlock()
        if properties.contains(StreamSource.allowProp) { p.setPropertyState(state(list, readOnly: false), forProperty: StreamSource.allowProp) }
        if properties.contains(StreamSource.deniedProp) { p.setPropertyState(state(last, readOnly: true), forProperty: StreamSource.deniedProp) }
        if properties.contains(StreamSource.wipeProp) { p.setPropertyState(state("", readOnly: false), forProperty: StreamSource.wipeProp) }
        return p
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if streamProperties.propertiesDictionary[StreamSource.wipeProp]?.value as? String == "wipe" {
            (device.source as? DeviceSource)?.setPrivacy(false)
            lock.lock(); allow = []; denied = ""; deniedCount = 0; lock.unlock()
            if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
            UserDefaults.standard.synchronize()
            klog.notice("wiped saved settings for uninstall")
            // Announce the cleared allow-list, so `kiyoctl guard` logs a wipe like any other change.
            stream.notifyPropertiesChanged([StreamSource.allowProp: state("", readOnly: false)])
            return
        }
        if let v = streamProperties.propertiesDictionary[StreamSource.privacyProp]?.value as? String {
            (device.source as? DeviceSource)?.setPrivacy(v == "on")
        }
        if let v = streamProperties.propertiesDictionary[StreamSource.allowProp]?.value as? String {
            let list = StreamSource.parse(v)
            lock.lock(); allow = list; lock.unlock()
            UserDefaults.standard.set(list.joined(separator: ","), forKey: "allow")
            klog.notice("allow-list -> \(list.isEmpty ? "off" : list.joined(separator: ","), privacy: .public)")
            stream.notifyPropertiesChanged([StreamSource.allowProp: state(list.joined(separator: ","), readOnly: false)])
        }
        if let json = streamProperties.propertiesDictionary[StreamSource.fxProp]?.value as? String {
            fx?.update(json: json)
        }
    }
    /// Allow-list on: an app that is not on it does not get this camera at all (one picture goes to every app,
    /// so there is no black picture for just one of them). The refusal is published for `kiyoctl guard`.
    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        let id = client.signingID ?? "unsigned-pid-\(client.pid)"
        lock.lock()
        if allow.isEmpty || StreamSource.allowed(id, allow) { lock.unlock(); return true }
        deniedCount += 1
        denied = "\(deniedCount) \(id)"
        let last = denied
        lock.unlock()
        klog.notice("allow-list refused \(id, privacy: .public)")
        stream.notifyPropertiesChanged([StreamSource.deniedProp: state(last, readOnly: true)])
        return false
    }

    func startStream() throws { (device.source as? DeviceSource)?.startStreaming() }
    func stopStream() throws { (device.source as? DeviceSource)?.stopStreaming() }
}

final class ProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var deviceSource: DeviceSource!

    init(clientQueue: DispatchQueue?) {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        deviceSource = DeviceSource(localizedName: "Kiyo Pro")
        do { try provider.addDevice(deviceSource.device) } catch { fatalError("addDevice: \(error)") }
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}
    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let p = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { p.manufacturer = "kiyoctl" }
        return p
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}
