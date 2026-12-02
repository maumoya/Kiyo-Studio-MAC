// CubeLUT — parses an Adobe/Resolve ".cube" 3D colour LUT into the RGBA float data
// that Core Image's CIColorCubeWithColorSpace wants. Lives in Shared so the app can
// validate a file on import and the camera can apply it, from the same code.
import Foundation

enum CubeLUT {
    /// Parsed cube: `size` is the per-edge dimension (N), `data` is N*N*N*4 Float32 RGBA
    /// laid out red-fastest — the order both .cube files and CIColorCube use.
    struct Parsed { let size: Int; let data: Data }

    /// Returns the parsed cube, or nil if the text is not a usable 3D LUT.
    static func parse(_ text: String) -> Parsed? {
        var size = 0
        var lo = SIMD3<Float>(0, 0, 0), hi = SIMD3<Float>(1, 1, 1)
        var rgb: [Float] = []

        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let head = p.first else { continue }
            switch head.uppercased() {
            case "TITLE": continue
            case "LUT_1D_SIZE": return nil                      // 1D LUTs not supported
            case "LUT_3D_SIZE": size = p.count > 1 ? Int(p[1]) ?? 0 : 0
            case "DOMAIN_MIN": if p.count >= 4, let a = Float(p[1]), let b = Float(p[2]), let c = Float(p[3]) { lo = SIMD3(a, b, c) }
            case "DOMAIN_MAX": if p.count >= 4, let a = Float(p[1]), let b = Float(p[2]), let c = Float(p[3]) { hi = SIMD3(a, b, c) }
            default:
                guard p.count >= 3, let r = Float(p[0]), let g = Float(p[1]), let b = Float(p[2]) else { continue }
                rgb.append(r); rgb.append(g); rgb.append(b)
            }
        }

        guard size >= 2, size <= 64, rgb.count == size * size * size * 3 else { return nil }

        let d = SIMD3<Float>(max(hi.x - lo.x, 1e-6), max(hi.y - lo.y, 1e-6), max(hi.z - lo.z, 1e-6))
        var out = [Float](); out.reserveCapacity(size * size * size * 4)
        var i = 0
        while i < rgb.count {
            out.append(min(max((rgb[i]     - lo.x) / d.x, 0), 1))
            out.append(min(max((rgb[i + 1] - lo.y) / d.y, 0), 1))
            out.append(min(max((rgb[i + 2] - lo.z) / d.z, 0), 1))
            out.append(1)
            i += 3
        }
        return Parsed(size: size, data: out.withUnsafeBytes { Data($0) })
    }
}
