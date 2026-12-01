import Foundation
import CoreMediaIO
import AVFoundation
import CoreImage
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
    /// "best" films at 1080p, "fast" at 720p (lighter on USB, CPU and the network).
    private var quality = "best"
    /// True while an app watches Kiyo Pro, so a plug or unplug can re-pick the camera.
    private var wanted = false
    private var using = ""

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
            .filter { $0.uniqueID != "6B1E5C0A-4C5B-4C0E-9B0A-4B49594F0001" && $0.modelID != "Kiyo Pro"
                && !$0.localizedName.contains("Kiyo Pro") }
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
            guard !self.session.isRunning else { return }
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
            // After the input, so a camera without 1080p (or 720p) takes its best size instead.
            let preset: AVCaptureSession.Preset = self.quality == "fast" ? .hd1280x720 : .hd1920x1080
            self.session.sessionPreset = self.session.canSetSessionPreset(preset) ? preset : .high
            let out = AVCaptureVideoDataOutput()
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: self.queue)
            if self.session.canAddOutput(out) { self.session.addOutput(out) }
            self.session.commitConfiguration()
            self.session.startRunning()
            klog.notice("session running=\(self.session.isRunning) inputs=\(self.session.inputs.count) outputs=\(self.session.outputs.count)")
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
        lastFrame = Date()
        var img = CIImage(cvPixelBuffer: pb)
        let e = img.extent
        if e.width != CGFloat(kWidth) || e.height != CGFloat(kHeight) {
            img = img.transformed(by: CGAffineTransform(scaleX: CGFloat(kWidth) / e.width,
                                                        y: CGFloat(kHeight) / e.height))
        }
        send(fx.process(pb, img))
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
        grabber.start()
        // While the Kiyo is unplugged or still starting, send a dark frame so apps do not freeze.
        let t = DispatchSource.makeTimerSource(queue: timerQueue)
        t.schedule(deadline: .now() + 1, repeating: 0.2)
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            if Date().timeIntervalSince(self.lastFrame) > 1 {
                self.grabber.start()
                self.send(CIImage(color: CIColor(red: 0.05, green: 0.05, blue: 0.07))
                    .cropped(to: CGRect(x: 0, y: 0, width: Int(kWidth), height: Int(kHeight))))
            }
        }
        t.resume(); idleTimer = t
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
    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration, StreamSource.fxProp, StreamSource.statusProp]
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
        return p
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let json = streamProperties.propertiesDictionary[StreamSource.fxProp]?.value as? String {
            fx?.update(json: json)
        }
    }
    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool { true }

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
