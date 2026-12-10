import AppKit
import ImageIO
import SwiftUI

/// A photo you can pinch to zoom, pan with two fingers, and double-click for 100% (or back to
/// fit). Swipes and the arrow keys move between photos. The full image loads off the main thread.
struct ZoomableImage: NSViewRepresentable {
    let url: URL
    let onSwipe: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ZoomScrollView {
        let v = ZoomScrollView()
        v.onSwipe = onSwipe
        context.coordinator.view = v
        context.coordinator.load(url)
        return v
    }

    func updateNSView(_ v: ZoomScrollView, context: Context) {
        v.onSwipe = onSwipe
        if context.coordinator.url != url { context.coordinator.load(url) }
    }

    @MainActor final class Coordinator {
        weak var view: ZoomScrollView?
        var url: URL?
        var task: Task<Void, Never>?

        func load(_ url: URL) {
            self.url = url
            task?.cancel()
            view?.setImage(nil)
            task = Task { [weak self] in
                let img = await Task.detached(priority: .userInitiated) { Self.decode(url) }.value
                guard !Task.isCancelled, self?.url == url else { return }
                self?.view?.setImage(img)
            }
        }

        /// The photo, upright, at most 6000 px, decoded into memory.
        nonisolated static func decode(_ url: URL) -> NSImage? {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceShouldCacheImmediately: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 6000]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
    }
}

final class ZoomScrollView: NSScrollView {
    var onSwipe: ((Int) -> Void)?
    private let imageView = PassThroughImageView()
    private var fitted = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        allowsMagnification = true
        minMagnification = 0.02
        maxMagnification = 8
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        let clip = CenteringClipView()
        clip.drawsBackground = false
        contentView = clip
        imageView.imageScaling = .scaleAxesIndependently
        imageView.setAccessibilityLabel("Photo")
        documentView = imageView
    }

    required init?(coder: NSCoder) { fatalError() }

    func setImage(_ image: NSImage?) {
        imageView.image = image
        imageView.frame = NSRect(origin: .zero, size: image?.size ?? .zero)
        fitted = true
        fit()
    }

    private var fitMagnification: CGFloat {
        guard let s = imageView.image?.size, s.width > 0, s.height > 0, bounds.width > 0 else { return 1 }
        return min(1, min(bounds.width / s.width, bounds.height / s.height))
    }

    private func fit() {
        minMagnification = min(fitMagnification, 1)
        magnification = fitMagnification
    }

    override func layout() {
        super.layout()
        if fitted { fit() } else { minMagnification = min(fitMagnification, 1) }
    }

    override func magnify(with event: NSEvent) {
        fitted = false  // so layout during the gesture does not snap back to fit
        super.magnify(with: event)
        fitted = abs(magnification - fitMagnification) < 0.001
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2 else { return super.mouseDown(with: event) }
        if fitted {
            let p = imageView.convert(event.locationInWindow, from: nil)
            // 100%: one photo pixel per screen pixel (or twice the fit, for small photos).
            let actual = 1 / (window?.backingScaleFactor ?? 2)
            fitted = false
            setMagnification(max(actual, fitMagnification * 2), centeredAt: p)
        } else {
            fitted = true
            animator().magnification = fitMagnification
        }
    }

    override func swipe(with event: NSEvent) {
        if event.deltaX != 0 { onSwipe?(event.deltaX > 0 ? -1 : 1) }
    }

    /// Two-finger horizontal flicks move between photos when the photo is not zoomed in.
    private var swipeAccum: CGFloat = 0
    private var swiped = false
    override func scrollWheel(with event: NSEvent) {
        guard fitted, event.hasPreciseScrollingDeltas, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else {
            return super.scrollWheel(with: event)
        }
        if event.phase == .began { swipeAccum = 0; swiped = false }
        swipeAccum += event.scrollingDeltaX
        if !swiped, abs(swipeAccum) > 120 {
            swiped = true  // one photo per gesture
            onSwipe?(swipeAccum > 0 ? -1 : 1)
        }
    }
}

/// Keeps a smaller-than-the-window image in the middle.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return r }
        if doc.frame.width < r.width { r.origin.x = (doc.frame.width - r.width) / 2 }
        if doc.frame.height < r.height { r.origin.y = (doc.frame.height - r.height) / 2 }
        return r
    }
}

/// Lets clicks reach the scroll view (double-click to zoom); an NSImageView would keep them.
final class PassThroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
