// age-bench: fits and measures the LOOK AGE estimate on FairFace (CC BY 4.0) face pictures, not on user frames.
//   extract LABELS.csv IMAGEDIR OUT.tsv   face landmarks, the old wrinkle formula and the feature print per picture
//   fit TRAIN.tsv AgeWeights.swift        ridge read-out on the train split (lambda picked on a 10% slice of train)
//   eval VAL.tsv                          mean absolute error in years, old formula vs AgeModel, on the held-out split
// FairFace labels ages in bins (0-2 ... 70+), so the target is the bin middle; "in-bin" error counts 0 inside the bin.
import Foundation
import CoreImage
import Vision

let bins: [(String, Double, Double, Double)] = [("0-2", 0, 2.99, 1), ("3-9", 3, 9.99, 6), ("10-19", 10, 19.99, 14.5),
    ("20-29", 20, 29.99, 24.5), ("30-39", 30, 39.99, 34.5), ("40-49", 40, 49.99, 44.5), ("50-59", 50, 59.99, 54.5),
    ("60-69", 60, 69.99, 64.5), ("more than 70", 70, 90, 75)]
func bin(_ label: String) -> (String, Double, Double, Double)? { bins.first { $0.0 == label } }

// MARK: the old estimate, copied from FXEngine.measureSkin (Effects.swift, build 21) for the "before" number.
struct Face {
    var eyeA: CGPoint, eyeB: CGPoint, box: CGRect
    var unit: CGFloat { max(hypot(eyeB.x - eyeA.x, eyeB.y - eyeA.y), box.width * 0.35) }
    var angle: CGFloat { let (a, b) = eyeA.x < eyeB.x ? (eyeA, eyeB) : (eyeB, eyeA); return atan2(b.y - a.y, b.x - a.x) }
    var eyeMid: CGPoint { CGPoint(x: (eyeA.x + eyeB.x) / 2, y: (eyeA.y + eyeB.y) / 2) }
    func at(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        let c = cos(angle), s = sin(angle), d = unit, m = eyeMid
        return CGPoint(x: m.x + (u * c - v * s) * d, y: m.y + (u * s + v * c) * d)
    }
}
func oldAge(_ img: CIImage, _ f: Face, _ measure: CIContext) -> Double? {
    let ext = img.extent
    let r = f.unit * 0.28
    func box(_ u: CGFloat, _ v: CGFloat, _ s: CGFloat = 1) -> CGRect {
        let p = f.at(u, v); return CGRect(x: p.x - r * s, y: p.y - r * s * 0.7, width: r * 2 * s, height: r * 1.4 * s).intersection(ext)
    }
    let cheeks = [box(-0.55, -0.75), box(0.55, -0.75)]
    let lines = [box(0, 0.75, 1.3), box(-0.95, 0.05, 0.7), box(0.95, 0.05, 0.7)]
    guard cheeks.allSatisfy({ $0.width > 8 && $0.height > 8 }) else { return nil }
    let gray = img.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
    func highPass(_ i: CIImage, _ sigma: CGFloat) -> CIImage {
        i.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey:
            i.clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: ext)])
    }
    func mean(_ i: CIImage, _ rects: [CGRect]) -> Double {
        var sum = 0.0, n = 0.0
        for rc in rects where rc.width > 4 && rc.height > 4 {
            let avg = i.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rc)])
            var px = [Float](repeating: 0, count: 4)
            measure.render(avg, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: nil)
            sum += Double(px[0]); n += 1
        }
        return n > 0 ? sum / n : 0
    }
    let fine = mean(highPass(gray, f.unit * 0.012), cheeks)
    let coarse = mean(highPass(gray, f.unit * 0.04), lines)
    func score(_ v: Double, _ lo: Double, _ hi: Double) -> Double { max(0, min(100, (v - lo) / (hi - lo) * 100)) }
    return max(18, min(80, 20 + score(coarse, 0.01, 0.07) * 0.45 + score(fine, 0.006, 0.05) * 0.15))
}

// MARK: extract
func centroid(_ p: [CGPoint]) -> CGPoint? {
    p.isEmpty ? nil : CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
}
func extract(_ labels: String, _ dir: String, _ out: String, limit: Int) throws {
    let rows = try String(contentsOfFile: labels, encoding: .utf8).split(separator: "\n").dropFirst().prefix(limit)
        .map { $0.split(separator: ",").map(String.init) }
    let base = URL(fileURLWithPath: dir)
    var lines = [String?](repeating: nil, count: rows.count)
    let lock = NSLock()
    var done = 0, noFace = 0
    let t0 = Date()
    DispatchQueue.concurrentPerform(iterations: 6) { worker in
        let ctx = CIContext(options: [.cacheIntermediates: false])
        var i = worker
        while i < rows.count {
            defer { i += 6 }
            autoreleasepool {
                let row = rows[i]
                guard row.count >= 2, let b = bin(row[1]), let src = CIImage(contentsOf: base.appendingPathComponent(row[0])) else { return }
                // The chips are tight crops; put them on a gray canvas twice the size so the face has room, as in a frame.
                let w = src.extent.width, h = src.extent.height
                let canvas = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: w * 2, height: h * 2))
                let img = src.transformed(by: CGAffineTransform(translationX: w / 2, y: h / 2)).composited(over: canvas)
                let req = VNDetectFaceLandmarksRequest()
                guard let cg = ctx.createCGImage(img, from: img.extent),
                      (try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])) != nil,
                      let o = (req.results ?? []).max(by: { $0.boundingBox.width < $1.boundingBox.width }),
                      let lm = o.landmarks, let ea = centroid(lm.leftEye?.pointsInImage(imageSize: img.extent.size) ?? []),
                      let eb = centroid(lm.rightEye?.pointsInImage(imageSize: img.extent.size) ?? []) else {
                    lock.lock(); noFace += 1; done += 1; lock.unlock(); return
                }
                let fbox = VNImageRectForNormalizedRect(o.boundingBox, Int(img.extent.width), Int(img.extent.height))
                let face = Face(eyeA: ea, eyeB: eb, box: fbox)
                let old = oldAge(img, face, ctx)
                guard let crop = AgeModel.crop(img, eyeA: ea, eyeB: eb, faceWidth: fbox.width, ctx: ctx),
                      let f = AgeModel.features(crop) else { lock.lock(); noFace += 1; done += 1; lock.unlock(); return }
                let line = "\(row[0])\t\(b.0)\t\(old.map { String(format: "%.2f", $0) } ?? "nan")\t" + f.map { String($0) }.joined(separator: ",")
                lock.lock(); lines[i] = line; done += 1
                if done % 2000 == 0 { print("\(done)/\(rows.count) \(Int(Date().timeIntervalSince(t0)))s") }
                lock.unlock()
            }
        }
    }
    try (lines.compactMap { $0 }.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    print("pictures \(rows.count), no face \(noFace), written \(lines.compactMap { $0 }.count), \(Int(Date().timeIntervalSince(t0)))s")
}

struct Row { var name: String; var bin: (String, Double, Double, Double); var old: Double?; var f: [Double] }
func load(_ path: String) throws -> [Row] {
    try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").compactMap { l in
        let p = l.split(separator: "\t", omittingEmptySubsequences: false)
        guard p.count == 4, let b = bin(String(p[1])) else { return nil }
        return Row(name: String(p[0]), bin: b, old: Double(p[2]).flatMap { $0.isNaN ? nil : $0 },
                   f: p[3].split(separator: ",").compactMap { Double($0) })
    }
}

// MARK: fit (ridge regression, normal equations solved with Cholesky)
func ridge(_ X: [[Double]], _ y: [Double], _ lambda: Double) -> [Double] {
    let d = X[0].count
    var A = [Double](repeating: 0, count: d * d), b = [Double](repeating: 0, count: d)
    for (x, t) in zip(X, y) {
        for i in 0..<d { let xi = x[i]; b[i] += xi * t; for j in i..<d { A[i * d + j] += xi * x[j] } }
    }
    for i in 0..<d { A[i * d + i] += lambda; for j in 0..<i { A[i * d + j] = A[j * d + i] } }
    // Cholesky A = L L^T
    var L = [Double](repeating: 0, count: d * d)
    for i in 0..<d {
        for j in 0...i {
            var s = A[i * d + j]
            for k in 0..<j { s -= L[i * d + k] * L[j * d + k] }
            L[i * d + j] = i == j ? sqrt(max(s, 1e-12)) : s / L[j * d + j]
        }
    }
    var z = [Double](repeating: 0, count: d)
    for i in 0..<d { var s = b[i]; for k in 0..<i { s -= L[i * d + k] * z[k] }; z[i] = s / L[i * d + i] }
    var w = [Double](repeating: 0, count: d)
    for i in stride(from: d - 1, through: 0, by: -1) { var s = z[i]; for k in (i + 1)..<d { s -= L[k * d + i] * w[k] }; w[i] = s / L[i * d + i] }
    return w
}
func fit(_ path: String, _ out: String) throws {
    let rows = try load(path)
    let d = rows[0].f.count
    var mean = [Double](repeating: 0, count: d), scale = [Double](repeating: 0, count: d)
    for r in rows { for i in 0..<d { mean[i] += r.f[i] } }
    for i in 0..<d { mean[i] /= Double(rows.count) }
    for r in rows { for i in 0..<d { scale[i] += (r.f[i] - mean[i]) * (r.f[i] - mean[i]) } }
    for i in 0..<d { scale[i] = max(sqrt(scale[i] / Double(rows.count)), 1e-6) }
    let X = rows.map { r in (0..<d).map { (r.f[$0] - mean[$0]) / scale[$0] } }
    let y = rows.map { $0.bin.3 }
    let bias = y.reduce(0, +) / Double(y.count)
    let yc = y.map { $0 - bias }
    // Pick lambda on a fixed 10% slice of train (every 10th row); the validation split stays unseen.
    let tr = X.indices.filter { $0 % 10 != 0 }, ho = X.indices.filter { $0 % 10 == 0 }
    var best = (lambda: 0.0, mae: Double.infinity)
    for lambda in [10.0, 100, 1000, 3000, 10000, 30000] {
        let w = ridge(tr.map { X[$0] }, tr.map { yc[$0] }, lambda)
        let mae = ho.map { i in abs(max(1, min(90, bias + zip(X[i], w).map(*).reduce(0, +))) - y[i]) }.reduce(0, +) / Double(ho.count)
        print(String(format: "lambda %7.0f  train-slice MAE %.2f", lambda, mae))
        if mae < best.mae { best = (lambda, mae) }
    }
    let w = ridge(X, yc, best.lambda)
    func arr(_ a: [Double]) -> String { a.map { String(format: "%.6g", $0) }.joined(separator: ", ") }
    let src = """
    // Generated by extras/age-bench (fit) from the FairFace train split (\(rows.count) faces, CC BY 4.0,
    // Kärkkäinen and Joo, WACV 2021). Ridge read-out on Vision feature print revision 2, lambda \(Int(best.lambda)).
    enum AgeWeights {
        static let bias = \(String(format: "%.6g", bias))
        static let mean: [Double] = [\(arr(mean))]
        static let scale: [Double] = [\(arr(scale))]
        static let w: [Double] = [\(arr(w))]
    }

    """
    try src.write(toFile: out, atomically: true, encoding: .utf8)
    print("lambda \(Int(best.lambda)), \(d) weights written to \(out)")
}

// MARK: eval
func eval(_ path: String) throws {
    let rows = try load(path)
    func report(_ name: String, _ pairs: [(Double, (String, Double, Double, Double))]) {
        let n = Double(pairs.count)
        let mae = pairs.map { abs($0.0 - $0.1.3) }.reduce(0, +) / n
        let inBin = pairs.map { p in p.0 < p.1.1 ? p.1.1 - p.0 : (p.0 > p.1.2 ? p.0 - p.1.2 : 0) }.reduce(0, +) / n
        let hit = Double(pairs.filter { $0.0 >= $0.1.1 && $0.0 <= $0.1.2 }.count) / n * 100
        print(String(format: "%-34@ n %5d  MAE %5.2f y  in-bin MAE %5.2f y  right bin %4.1f%%", name as NSString, pairs.count, mae, inBin, hit))
    }
    for (label, keep) in [("all ages", { (_: Row) in true }), ("adults 20+", { (r: Row) in r.bin.1 >= 20 })] {
        let rs = rows.filter(keep)
        report("before (wrinkle formula), \(label)", rs.map { ($0.old ?? 18, $0.bin) })
        report("after (AgeModel), \(label)", rs.compactMap { r in AgeModel.years(r.f.map { Float($0) }).map { ($0, r.bin) } })
    }
    let skipped = rows.filter { AgeModel.years($0.f.map { Float($0) }) == nil }.count
    print("held-out faces \(rows.count); AgeModel gave no number on \(skipped); old formula gave none on \(rows.filter { $0.old == nil }.count) (counted as 18, its floor)")
}

let a = CommandLine.arguments
switch a.count > 1 ? a[1] : "" {
case "extract" where a.count >= 5: try extract(a[2], a[3], a[4], limit: a.count > 5 ? Int(a[5]) ?? .max : .max)
case "fit" where a.count >= 4: try fit(a[2], a[3])
case "eval" where a.count >= 3: try eval(a[2])
default: print("usage: age-bench extract LABELS.csv IMAGEDIR OUT.tsv [N] | fit TRAIN.tsv AgeWeights.swift | eval VAL.tsv"); exit(2)
}
