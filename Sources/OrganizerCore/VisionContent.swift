import CoreGraphics
import Foundation
import CoreML
import Vision

/// Background reading runs Vision on the CPU: from a background app, requests sent to the Neural
/// Engine could wait forever (seen on macOS 27 with text recognition), stalling the whole queue.
enum VisionCompute {
    static func useCPU(_ request: VNRequest) {
        if #available(macOS 14.0, *) {
            guard let stages = try? request.supportedComputeStageDevices else { return }
            for (stage, devices) in stages {
                if let cpu = devices.first(where: { if case .cpu = $0 { return true } else { return false } }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        }
    }
}

/// Reads words in images with Vision, on this Mac.
public enum VisionText {
    /// A quick look first: most photos have no words, and the fast pass finds that cheaply. When it
    /// finds some, the accurate pass (with language correction and automatic language detection)
    /// reads them properly.
    public static func recognize(_ image: CGImage, minimumFastHits: Int = 1) -> String {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let fast = VNRecognizeTextRequest()
        fast.recognitionLevel = .fast
        fast.usesLanguageCorrection = false
        VisionCompute.useCPU(fast)
        guard (try? handler.perform([fast])) != nil,
              (fast.results?.filter { ($0.topCandidates(1).first?.confidence ?? 0) > 0.3 }.count ?? 0) >= minimumFastHits else { return "" }
        return accurate(image, handler: handler)
    }

    /// The accurate pass alone (scanned pages, where text is expected).
    public static func accurate(_ image: CGImage, handler: VNImageRequestHandler? = nil) -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        VisionCompute.useCPU(req)
        let h = handler ?? VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? h.perform([req])) != nil else { return "" }
        // Top to bottom, left to right, so lines read in order.
        let lines = (req.results ?? []).sorted {
            abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.01 ? $0.boundingBox.midY > $1.boundingBox.midY
                : $0.boundingBox.minX < $1.boundingBox.minX
        }
        return lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

/// Vision labels (things and scenes) plus words in the photo.
public struct VisionPhotoContentAnalyzer: PhotoContentAnalyzing {
    public init() {}

    public func analyze(_ image: CGImage) throws -> PhotoContent {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let classify = VNClassifyImageRequest()
        VisionCompute.useCPU(classify)
        try handler.perform([classify])
        // Vision returns a confidence for every one of ~1,300 labels; keep the believable ones.
        let labels = (classify.results ?? [])
            .filter { $0.confidence >= Float(PhotoContentStore.minimumConfidence) || $0.hasMinimumPrecision(0.7, forRecall: 0.3) }
            .sorted { $0.confidence > $1.confidence }
            .prefix(25)
            .map { (name: $0.identifier, confidence: max(Double($0.confidence), PhotoContentStore.minimumConfidence)) }
        let text = VisionText.recognize(image, minimumFastHits: 2)
        return PhotoContent(labels: Array(labels), text: text)
    }
}
