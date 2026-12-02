// Look age from the face: Apple Vision's image feature print of a level, face-sized crop, then a small linear
// read-out (AgeWeights.swift) fitted on the FairFace training set (CC BY 4.0, Kärkkäinen and Joo, WACV 2021).
// OS frameworks only: no model file, no download. The crop lives in memory for one call; nothing is saved or sent.
// extras/age-bench builds this same file to fit the weights and to measure the error on the held-out FairFace set.
import Foundation
import CoreImage
import Vision

enum AgeModel {
    /// Feature print revision the weights were fitted on. A different revision gives different numbers, so the
    /// estimate turns itself off rather than guess.
    static let revision = VNGenerateImageFeaturePrintRequestRevision2
    static let side = 224

    /// Level crop around the face: eyes horizontal, a square of 3.2 eye distances, centred a little below the eyes.
    /// `eyeA` and `eyeB` are the eye centres in `img` coordinates.
    static func crop(_ img: CIImage, eyeA: CGPoint, eyeB: CGPoint, faceWidth: CGFloat, ctx: CIContext) -> CGImage? {
        let (l, r) = eyeA.x < eyeB.x ? (eyeA, eyeB) : (eyeB, eyeA)
        let unit = max(hypot(r.x - l.x, r.y - l.y), faceWidth * 0.35)
        guard unit > 8 else { return nil }
        let angle = atan2(r.y - l.y, r.x - l.x)
        let mid = CGPoint(x: (l.x + r.x) / 2, y: (l.y + r.y) / 2)
        let c = cos(angle), s = sin(angle), down = unit * 0.3
        let centre = CGPoint(x: mid.x + down * s, y: mid.y - down * c)
        let scale = CGFloat(side) / (unit * 3.2)
        let t = CGAffineTransform(translationX: -centre.x, y: -centre.y)
            .concatenating(CGAffineTransform(rotationAngle: -angle))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: CGFloat(side) / 2, y: CGFloat(side) / 2))
        let out = img.clampedToExtent().transformed(by: t).cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.createCGImage(out, from: out.extent)
    }

    static func features(_ face: CGImage) -> [Float]? {
        let req = VNGenerateImageFeaturePrintRequest()
        req.revision = revision
        req.imageCropAndScaleOption = .scaleFill
        do { try VNImageRequestHandler(cgImage: face, options: [:]).perform([req]) } catch { return nil }
        guard let fp = req.results?.first as? VNFeaturePrintObservation, fp.elementType == .float else { return nil }
        return fp.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Years, from the feature print. nil when the weights do not fit the print (other revision or no weights).
    static func years(_ f: [Float]) -> Double? {
        guard f.count == AgeWeights.w.count, !f.isEmpty else { return nil }
        var y = AgeWeights.bias
        for i in 0..<f.count {
            let z: Double = (Double(f[i]) - AgeWeights.mean[i]) / AgeWeights.scale[i]
            y += z * AgeWeights.w[i]
        }
        return max(1, min(90, y))
    }

    static func estimate(_ img: CIImage, eyeA: CGPoint, eyeB: CGPoint, faceWidth: CGFloat, ctx: CIContext) -> Double? {
        guard let face = crop(img, eyeA: eyeA, eyeB: eyeB, faceWidth: faceWidth, ctx: ctx),
              let f = features(face) else { return nil }
        return years(f)
    }
}
