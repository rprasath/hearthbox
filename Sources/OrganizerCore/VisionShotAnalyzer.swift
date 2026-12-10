import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Scores photos with Apple's on-device Vision framework: aesthetics and "utility" (macOS 15+),
/// face capture quality, closed eyes (from face landmarks), feature prints for similar shots,
/// and sharpness. Works on a 1024-pixel copy, so it is quick and never changes the file.
public struct VisionShotAnalyzer: ShotAnalyzing {
    public init() {}

    /// Eye height ÷ width below this counts as closed.
    public static let closedEyeRatio: Double = 0.16

    public func analyze(_ url: URL, wantFeature: Bool) throws -> ShotAnalysis {
        guard let image = PhotoMetadata.thumbnail(of: url, maxPixel: 1024) else { return ShotAnalysis() }
        var out = ShotAnalysis(sharpness: Sharpness.of(image))
        let handler = VNImageRequestHandler(cgImage: image, options: [:])

        var requests: [VNRequest] = []
        let quality = VNDetectFaceCaptureQualityRequest()
        let landmarks = VNDetectFaceLandmarksRequest()
        requests += [quality, landmarks]
        let feature = wantFeature ? VNGenerateImageFeaturePrintRequest() : nil
        if let feature { requests.append(feature) }
        var aesthetics: VNRequest?
        if #available(macOS 15.0, *) {
            let r = VNCalculateImageAestheticsScoresRequest()
            aesthetics = r
            requests.append(r)
        }
        try? handler.perform(requests)

        if #available(macOS 15.0, *), let r = aesthetics as? VNCalculateImageAestheticsScoresRequest,
           let obs = r.results?.first {
            out.aesthetics = Double(obs.overallScore)
            out.isUtility = obs.isUtility
        }
        let qualities = (quality.results ?? []).compactMap(\.faceCaptureQuality).map(Double.init)
        if !qualities.isEmpty { out.faceQuality = qualities.reduce(0, +) / Double(qualities.count) }
        let faces = landmarks.results ?? []
        out.faces = max(faces.count, qualities.count)
        out.eyesClosed = faces.compactMap { f -> CGRect? in
            guard let l = f.landmarks, let left = l.leftEye, let right = l.rightEye else { return nil }
            let ratio = (Self.openness(left) + Self.openness(right)) / 2
            guard ratio < Self.closedEyeRatio else { return nil }
            let b = f.boundingBox  // Vision: normalized, bottom-left origin
            return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
        if let obs = feature?.results?.first as? VNFeaturePrintObservation {
            out.feature = Self.floats(obs)
        }
        return out
    }

    /// Height ÷ width of an eye outline (small when the eye is shut).
    static func openness(_ region: VNFaceLandmarkRegion2D) -> Double {
        let pts = region.normalizedPoints
        guard pts.count >= 4 else { return 1 }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let w = (xs.max() ?? 0) - (xs.min() ?? 0)
        let h = (ys.max() ?? 0) - (ys.min() ?? 0)
        return w > 0 ? Double(h / w) : 1
    }

    static func floats(_ obs: VNFeaturePrintObservation) -> [Float] {
        let n = obs.elementCount
        switch obs.elementType {
        case .float:
            return obs.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(n)) }
        case .double:
            return obs.data.withUnsafeBytes { $0.bindMemory(to: Double.self).prefix(n).map(Float.init) }
        default:
            return []
        }
    }
}
