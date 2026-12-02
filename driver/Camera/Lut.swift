// A colour LUT the owner imported (a .cube file). Kiyo Studio copies it into the shared app
// group folder (SharedMedia); the camera reads and applies it here. Mirrors MediaBackground:
// one filter is built when the "file-name?stamp" key changes, then reused every frame.
import CoreImage

final class LUTBank {
    private var key = ""
    private var filter: CIFilter?
    private let space = CGColorSpace(name: CGColorSpace.sRGB)

    /// `lut` is "file-name?stamp"; returns `img` graded, or nil if the LUT is missing/unreadable.
    func apply(_ img: CIImage, _ lut: String) -> CIImage? {
        if lut != key { load(lut) }
        guard let f = filter else { return nil }
        f.setValue(img, forKey: kCIInputImageKey)
        return f.outputImage
    }

    private func load(_ lut: String) {
        key = lut; filter = nil
        let name = lut.split(separator: "?").first.map(String.init) ?? ""
        guard !name.isEmpty, !name.contains("/"), !name.contains("..") else { return }
        guard let url = SharedMedia.folder?.appendingPathComponent(name),
              let text = try? String(contentsOf: url, encoding: .utf8),
              let cube = CubeLUT.parse(text) else {
            klog.error("lut: cannot read \(name, privacy: .public)")
            return
        }
        let f = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": cube.size,
            "inputCubeData": cube.data,
            "inputColorSpace": space as Any,
        ])
        filter = f
    }
}
