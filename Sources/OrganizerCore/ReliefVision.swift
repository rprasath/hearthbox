import CoreGraphics
import Foundation
import ImageIO
import Vision

/// On-device analysis of a Photos item's local thumbnail for iCloud relief: the shot scorer
/// (sharpness, faces, closed eyes), whether faces look like a named family member, and whether the
/// picture is a receipt, bill or ID (a document shape with lines of text).
public enum ReliefVision {
    /// Feature-print distance under which a face counts as a family member's. Generous on purpose:
    /// "Photos of other people" should rather miss a stranger than list family.
    public static let familyDistance: Float = 0.9

    public static func analyze(_ image: CGImage, family: [VNFeaturePrintObservation]?) -> ReliefAnalysis {
        var out = ReliefAnalysis()
        // Shot scorer on a temporary copy (it reads files).
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hearthbox-relief-\(UUID().uuidString).jpg")
        if let dest = CGImageDestinationCreateWithURL(tmp as CFURL, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, image, nil)
            if CGImageDestinationFinalize(dest), let shot = try? VisionShotAnalyzer().analyze(tmp, wantFeature: false) {
                out.sharpness = shot.sharpness
                out.faces = shot.faces
                out.eyesClosed = shot.eyesClosed.count
            }
        }
        try? FileManager.default.removeItem(at: tmp)

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let faces = VNDetectFaceRectanglesRequest()
        let doc = VNDetectDocumentSegmentationRequest()
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .fast
        text.usesLanguageCorrection = false
        try? handler.perform([faces, doc, text])
        let rects = faces.results ?? []
        out.faces = max(out.faces, rects.count)
        if let family, !family.isEmpty, !rects.isEmpty {
            var found = 0
            for r in rects {
                guard let print = facePrint(image, normalized: r.boundingBox, bottomLeft: true) else { continue }
                let near = family.contains { f in
                    var d: Float = .infinity
                    return (try? print.computeDistance(&d, to: f)) != nil && d < familyDistance
                }
                if near { found += 1 }
            }
            out.familyFaces = found
        }
        let lines = (text.results ?? []).filter { $0.confidence > 0.3 }.count
        if let d = doc.results?.first, d.confidence > 0.8 {
            let b = d.boundingBox
            out.isDocument = b.width * b.height > 0.25 && lines >= 5
        } else {
            out.isDocument = lines >= 12 && rects.isEmpty
        }
        return out
    }

    /// A feature print of one face. `normalized` is Vision's box (bottom-left origin) or, with
    /// `bottomLeft: false`, Hearthbox's stored box (top-left origin).
    public static func facePrint(_ image: CGImage, normalized b: CGRect, bottomLeft: Bool) -> VNFeaturePrintObservation? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let y = bottomLeft ? (1 - b.maxY) : b.minY
        // A little margin around the face.
        let rect = CGRect(x: (b.minX - b.width * 0.15) * w, y: (y - b.height * 0.15) * h, width: b.width * 1.3 * w, height: b.height * 1.3 * h)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard rect.width >= 16, rect.height >= 16, let crop = image.cropping(to: rect) else { return nil }
        let req = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([req])
        return req.results?.first
    }

    /// Reference prints for named family members: a few faces each, from the indexed photos.
    public static func familyPrints(index: FileIndex, perPerson: Int = 6) -> [VNFeaturePrintObservation] {
        let rows = (try? index.db.query("""
            SELECT f.path, f.x, f.y, f.w, f.h, p.person_id FROM faces f JOIN face_people p ON p.face_id = f.face_id ORDER BY p.person_id
            """)) ?? []
        var count: [Int64: Int] = [:]
        var out: [VNFeaturePrintObservation] = []
        for r in rows {
            guard let path = r.string("path"), let person = r.int("person_id"), (count[person] ?? 0) < perPerson,
                  let image = PhotoMetadata.thumbnail(of: URL(fileURLWithPath: path), maxPixel: 1024) else { continue }
            let box = CGRect(x: r.double("x") ?? 0, y: r.double("y") ?? 0, width: r.double("w") ?? 0, height: r.double("h") ?? 0)
            if let p = facePrint(image, normalized: box, bottomLeft: false) { out.append(p); count[person, default: 0] += 1 }
        }
        return out
    }
}
