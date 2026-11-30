// A picture or video the owner picked as the background (Zoom-style). Kiyo Studio copies it to
// the shared app group folder (SharedMedia), the one place the camera may read; videos loop.
import AVFoundation
import CoreImage

final class MediaBackground {
    private var key = ""
    private var still: CIImage?
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var asset: AVURLAsset?
    private var frame: CIImage?
    private var clockStart = Date()
    private var nextPTS = 0.0
    private var fitted: (CIImage, CGRect, ObjectIdentifier)?

    /// `media` is "file-name?stamp"; returns the background fitted to `ext`, or nil if none.
    func image(_ media: String, ext: CGRect) -> CIImage? {
        if media != key { load(media) }
        if let s = still { return fit(s, ext) }
        guard asset != nil else { return nil }
        let t = Date().timeIntervalSince(clockStart)
        while t >= nextPTS {
            guard let out = output, let sb = out.copyNextSampleBuffer() else { restart(); break }
            if let pb = CMSampleBufferGetImageBuffer(sb) { frame = CIImage(cvPixelBuffer: pb) }
            nextPTS = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        }
        return frame.map { fit($0, ext) }
    }

    private func load(_ media: String) {
        key = media; still = nil; reader?.cancelReading(); reader = nil; output = nil; asset = nil; frame = nil; fitted = nil
        let name = media.split(separator: "?").first.map(String.init) ?? ""
        guard !name.isEmpty, !name.contains("/"), !name.contains("..") else { return }
        guard let url = SharedMedia.folder?.appendingPathComponent(name) else { return }
        if ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) {
            asset = AVURLAsset(url: url); restart()
        } else {
            still = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
            if still == nil { klog.error("media: cannot read \(name, privacy: .public)") }
        }
    }

    private func restart() {
        reader?.cancelReading()
        guard let a = asset, let track = a.tracks(withMediaType: .video).first, let r = try? AVAssetReader(asset: a) else {
            asset = nil; return
        }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        o.alwaysCopiesSampleData = false
        guard r.canAdd(o) else { asset = nil; return }
        r.add(o); r.startReading()
        reader = r; output = o; clockStart = Date(); nextPTS = 0
    }

    /// Fills the frame like Zoom does: scaled to cover, centred, cropped.
    private func fit(_ img: CIImage, _ ext: CGRect) -> CIImage {
        if still != nil, let f = fitted, f.1 == ext, f.2 == ObjectIdentifier(img) { return f.0 }
        let e = img.extent
        let k = max(ext.width / e.width, ext.height / e.height)
        let out = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: k, y: k))
            .concatenating(CGAffineTransform(translationX: (ext.width - e.width * k) / 2 + ext.minX,
                                             y: (ext.height - e.height * k) / 2 + ext.minY))).cropped(to: ext)
        if still != nil { fitted = (out, ext, ObjectIdentifier(img)) }
        return out
    }
}
