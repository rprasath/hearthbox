import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// What goes into a timeline video, worked out before anything is rendered.
public struct TimelinePlan: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        public let path: String
        public let isVideo: Bool
        public let start: Double
        public let duration: Double
        public let caption: String?
        /// Ken Burns: the part of the photo shown at the start and at the end (0…1, top-left origin).
        public let from: CGRect
        public let to: CGRect
    }

    public let segments: [Segment]
    public let duration: Double
    public static let crossfade: Double = 0.5
    public static let musicFadeOut: Double = 3

    /// Lengths offered: 1, 3 or 5 minutes.
    public static let lengths: [Double] = [60, 180, 300]

    /// Picks evenly spread items (oldest first) to fill `length` seconds: photos 2.5–6 s each,
    /// clips at most `clipSeconds`. With few items the video is shorter than `length` rather than
    /// showing a photo for too long.
    public static func make(_ items: [(file: IndexedFile, caption: String?)], length: Double,
                            includeClips: Bool, clipSeconds: Double = 4) -> TimelinePlan {
        let usable = items.filter { $0.file.kind == .photo || (includeClips && $0.file.kind == .video) }
            .sorted { $0.file.bestDate < $1.file.bestDate }
        guard !usable.isEmpty, length > 0 else { return TimelinePlan(segments: [], duration: 0) }
        let ideal = 3.5
        let fits = max(1, Int(length / ideal))
        let chosen: [(file: IndexedFile, caption: String?)]
        if usable.count <= fits {
            chosen = usable
        } else {
            let step = Double(usable.count) / Double(fits)
            chosen = (0..<fits).map { usable[min(usable.count - 1, Int(Double($0) * step))] }
        }
        let clipTotal = chosen.filter { $0.file.kind == .video }.count
        let photoCount = chosen.count - clipTotal
        let clipTime = Double(clipTotal) * clipSeconds
        let perPhoto = photoCount == 0 ? 0 : min(6, max(2.5, (length - clipTime) / Double(photoCount)))
        var t = 0.0
        var segments: [Segment] = []
        for (i, item) in chosen.enumerated() {
            let video = item.file.kind == .video
            let d = video ? clipSeconds : perPhoto
            let (from, to) = kenBurns(i)
            segments.append(Segment(path: item.file.path, isVideo: video, start: t, duration: d, caption: item.caption,
                                    from: video ? unit : from, to: video ? unit : to))
            t += d
        }
        return TimelinePlan(segments: segments, duration: t)
    }

    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Alternates zooming in and out, drifting a different way each time.
    static func kenBurns(_ i: Int) -> (CGRect, CGRect) {
        let zoomed: CGFloat = 0.86
        let corners: [CGPoint] = [CGPoint(x: 0, y: 0), CGPoint(x: 1 - zoomed, y: 1 - zoomed),
                                  CGPoint(x: 1 - zoomed, y: 0), CGPoint(x: 0, y: 1 - zoomed)]
        let c = corners[i % corners.count]
        let tight = CGRect(x: c.x, y: c.y, width: zoomed, height: zoomed)
        return i % 2 == 0 ? (unit, tight) : (tight, unit)
    }

    /// The segment showing at `time`, with how far into it we are (0…1).
    public func segment(at time: Double) -> (index: Int, progress: Double)? {
        guard let i = segments.lastIndex(where: { $0.start <= time }) else { return nil }
        let s = segments[i]
        return (i, min(1, max(0, (time - s.start) / s.duration)))
    }

    /// Volume of the music at `time`: full, then fading out over the last few seconds.
    public func musicVolume(at time: Double) -> Double {
        let fadeStart = duration - Self.musicFadeOut
        return time <= fadeStart ? 1 : max(0, (duration - time) / Self.musicFadeOut)
    }
}

/// Renders a `TimelinePlan` to an H.264 MP4 at 1920×1080, 30 fps, with an optional music track
/// trimmed to the video's length and faded out at the end. Clips play muted (the music carries).
public final class TimelineVideoMaker: @unchecked Sendable {
    public struct Options: Sendable {
        public var size = CGSize(width: 1920, height: 1080)
        public var fps: Int32 = 30
        public var captions = true
        public var music: URL?
        public init() {}
    }

    public enum Failure: Error { case cannotWrite, cancelled }

    private let plan: TimelinePlan
    private let options: Options

    public init(plan: TimelinePlan, options: Options = Options()) {
        self.plan = plan
        self.options = options
    }

    /// Writes the video to `output`; `progress` gets 0…1. Throws `Failure.cancelled` when
    /// `isCancelled` turns true (the half-written file is removed).
    public func render(to output: URL, progress: @escaping @Sendable (Double) -> Void = { _ in },
                       isCancelled: @escaping @Sendable () -> Bool = { false }) async throws {
        try? FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let silent = options.music == nil ? output : output.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).mp4")
        try? FileManager.default.removeItem(at: silent)
        do {
            try writeFrames(to: silent, progress: { progress($0 * (self.options.music == nil ? 1 : 0.9)) }, isCancelled: isCancelled)
            if let music = options.music {
                try await addMusic(music, video: silent, output: output)
                try? FileManager.default.removeItem(at: silent)
            }
            progress(1)
        } catch {
            try? FileManager.default.removeItem(at: silent)
            if silent != output { try? FileManager.default.removeItem(at: output) }
            throw error
        }
    }

    private func writeFrames(to url: URL, progress: (Double) -> Void, isCancelled: () -> Bool) throws {
        let w = Int(options.size.width), h = Int(options.size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 10_000_000]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h
        ])
        guard writer.canAdd(input) else { throw Failure.cannotWrite }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.cannotWrite }
        writer.startSession(atSourceTime: .zero)

        let frames = Int((plan.duration * Double(options.fps)).rounded(.up))
        var images: [Int: CGImage] = [:]
        func image(_ i: Int, at seconds: Double) -> CGImage? {
            let s = plan.segments[i]
            if s.isVideo { return Self.videoFrame(URL(fileURLWithPath: s.path), at: seconds - s.start, maxPixel: max(w, h)) }
            if let hit = images[i] { return hit }
            images = images.filter { abs($0.key - i) <= 1 }  // keep memory small
            let img = PhotoMetadata.thumbnail(of: URL(fileURLWithPath: s.path), maxPixel: 2400)
            images[i] = img
            return img
        }

        for frame in 0..<frames {
            if isCancelled() { writer.cancelWriting(); throw Failure.cancelled }
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            let t = Double(frame) / Double(options.fps)
            guard let pool = adaptor.pixelBufferPool else { throw Failure.cannotWrite }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw Failure.cannotWrite }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                drawFrame(ctx, time: t, image: image)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: options.fps))
            if frame % 15 == 0 { progress(Double(frame) / Double(max(1, frames))) }
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw writer.error ?? Failure.cannotWrite }
    }

    private func drawFrame(_ ctx: CGContext, time: Double, image: (Int, Double) -> CGImage?) {
        let size = options.size
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        guard let (i, p) = plan.segment(at: time) else { return }
        draw(i, progress: p, alpha: 1, ctx: ctx, time: time, image: image)
        // Cross-fade into the next segment during the last half second.
        let s = plan.segments[i]
        let left = s.start + s.duration - time
        if left < TimelinePlan.crossfade, i + 1 < plan.segments.count {
            draw(i + 1, progress: 0, alpha: 1 - left / TimelinePlan.crossfade, ctx: ctx, time: time, image: image)
        }
    }

    private func draw(_ i: Int, progress p: Double, alpha: Double, ctx: CGContext, time: Double, image: (Int, Double) -> CGImage?) {
        let s = plan.segments[i]
        guard let img = image(i, max(time, s.start)) else { return }
        let size = options.size
        // Current crop (Ken Burns), eased.
        let e = CGFloat(p * p * (3 - 2 * p))
        let r = CGRect(x: s.from.minX + (s.to.minX - s.from.minX) * e, y: s.from.minY + (s.to.minY - s.from.minY) * e,
                       width: s.from.width + (s.to.width - s.from.width) * e,
                       height: s.from.height + (s.to.height - s.from.height) * e)
        // Fill the frame with the photo (aspect fill), then show the crop `r` of that.
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let fill = max(size.width / iw, size.height / ih)
        let base = CGSize(width: iw * fill, height: ih * fill)
        let zoom = 1 / max(r.width, 0.01)
        let drawSize = CGSize(width: base.width * zoom, height: base.height * zoom)
        let originX = -(base.width - size.width) / 2 * zoom - r.minX * size.width * zoom
        let originYTop = -(base.height - size.height) / 2 * zoom - r.minY * size.height * zoom
        let rect = CGRect(x: originX, y: size.height - originYTop - drawSize.height, width: drawSize.width, height: drawSize.height)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(alpha))
        ctx.interpolationQuality = .high
        ctx.draw(img, in: rect)
        ctx.restoreGState()
        if options.captions, let caption = s.caption, !caption.isEmpty { drawCaption(caption, ctx: ctx, alpha: alpha) }
    }

    private func drawCaption(_ text: String, ctx: CGContext, alpha: Double) {
        let font = CTFontCreateWithName("Helvetica Neue Medium" as CFString, 54, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        let pad: CGFloat = 28
        let box = CGRect(x: 80, y: 80, width: bounds.width + pad * 2, height: bounds.height + pad * 1.4)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(alpha))
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 16, cornerHeight: 16, transform: nil))
        ctx.fillPath()
        ctx.textPosition = CGPoint(x: box.minX + pad, y: box.minY + pad * 0.7 - bounds.minY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func videoFrame(_ url: URL, at seconds: Double, maxPixel: Int) -> CGImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        return try? gen.copyCGImage(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600), actualTime: nil)
    }

    private func addMusic(_ music: URL, video: URL, output: URL) async throws {
        let comp = AVMutableComposition()
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: music)
        let length = CMTime(seconds: plan.duration, preferredTimescale: 600)
        guard let vTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
              let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.cannotWrite }
        try cv.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: vTrack, at: .zero)

        var mix: AVMutableAudioMix?
        if let aTrack = try await audioAsset.loadTracks(withMediaType: .audio).first,
           let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let musicLength = try await audioAsset.load(.duration)
            // Loop the music if it is shorter than the video.
            var at = CMTime.zero
            while at < length {
                let piece = CMTimeMinimum(musicLength, length - at)
                guard piece.seconds > 0.05 else { break }
                try ca.insertTimeRange(CMTimeRange(start: .zero, duration: piece), of: aTrack, at: at)
                at = at + piece
            }
            let params = AVMutableAudioMixInputParameters(track: ca)
            let fade = CMTime(seconds: min(TimelinePlan.musicFadeOut, plan.duration), preferredTimescale: 600)
            params.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: length - fade, duration: fade))
            let m = AVMutableAudioMix()
            m.inputParameters = [params]
            mix = m
        }
        // Re-encoding is needed for the fade-out to apply (pass-through ignores the audio mix).
        guard let export = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else { throw Failure.cannotWrite }
        export.audioMix = mix
        try? FileManager.default.removeItem(at: output)
        export.outputURL = output
        export.outputFileType = .mp4
        export.timeRange = CMTimeRange(start: .zero, duration: length)
        await export.export()
        if export.status != .completed { throw export.error ?? Failure.cannotWrite }
    }
}
