import AppKit
import QuartzCore

/// Scroll benchmark, for development only. Off unless the app is started with
/// `ORGANIZER_PERF=<output file>`: it then scrolls the photo grid top to bottom twice (cold, then
/// warm caches) at a steady speed, records frame times, how many visible cells were still blank,
/// and memory use, writes the results as JSON and quits.
@MainActor
final class PerfProbe: NSObject {
    private static var current: PerfProbe?

    static func attachIfEnabled(to scroll: NSScrollView) {
        guard current == nil, let out = ProcessInfo.processInfo.environment["ORGANIZER_PERF"], !out.isEmpty else { return }
        let speed = Double(ProcessInfo.processInfo.environment["ORGANIZER_PERF_SPEED"] ?? "") ?? 4000
        let probe = PerfProbe(scroll: scroll, output: URL(fileURLWithPath: out), speed: speed)
        current = probe
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { probe.start() }
    }

    private weak var scroll: NSScrollView?
    private let output: URL
    private let speed: Double   // points per second
    private var link: CADisplayLink?
    private var pass = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var startTime: CFTimeInterval = 0
    private var frames: [Double] = []
    private var blankSamples: [Double] = []
    private var peakFootprint: UInt64 = 0
    private var results: [[String: Any]] = []

    private init(scroll: NSScrollView, output: URL, speed: Double) {
        self.scroll = scroll
        self.output = output
        self.speed = speed
    }

    private func start() {
        guard let scroll else { return }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        frames = []; blankSamples = []; lastTimestamp = 0; startTime = 0
        peakFootprint = Self.footprint()
        let l = scroll.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let scroll, let doc = scroll.documentView else { return }
        if startTime == 0 { startTime = l.timestamp }
        if lastTimestamp > 0 { frames.append((l.timestamp - lastTimestamp) * 1000) }
        lastTimestamp = l.timestamp
        let maxY = max(0, doc.frame.height - scroll.contentView.bounds.height)
        let y = min(maxY, (l.timestamp - startTime) * speed)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)

        if let cv = doc as? NSCollectionView, frames.count % 6 == 0 {
            let visible = cv.visibleItems()
            if !visible.isEmpty {
                let blank = visible.filter { ($0 as? PhotoCell)?.hasImage == false }.count
                blankSamples.append(Double(blank) / Double(visible.count))
            }
        }
        peakFootprint = max(peakFootprint, Self.footprint())
        if y >= maxY { finishPass(height: doc.frame.height, items: (doc as? NSCollectionView).map(Self.itemCount) ?? 0) }
    }

    private func finishPass(height: CGFloat, items: Int) {
        link?.invalidate(); link = nil
        let sorted = frames.sorted()
        func pct(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        let refresh = 1000.0 / Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
        let duration = frames.reduce(0, +) / 1000
        results.append([
            "pass": pass == 0 ? "cold" : "warm",
            "photos": items,
            "scrolledPoints": Int(height),
            "seconds": (duration * 10).rounded() / 10,
            "frames": frames.count,
            "averageFPS": duration > 0 ? (Double(frames.count) / duration).rounded() : 0,
            "medianFrameMs": (pct(0.5) * 10).rounded() / 10,
            "p95FrameMs": (pct(0.95) * 10).rounded() / 10,
            "p99FrameMs": (pct(0.99) * 10).rounded() / 10,
            "longestFrameMs": ((sorted.last ?? 0) * 10).rounded() / 10,
            "hitches(>2 frames)": frames.filter { $0 > refresh * 2.5 }.count,
            "blankCellsAverage%": blankSamples.isEmpty ? 0 : (blankSamples.reduce(0, +) / Double(blankSamples.count) * 1000).rounded() / 10,
            "peakMemoryMB": Int(peakFootprint / 1_048_576),
            "endMemoryMB": Int(Self.footprint() / 1_048_576)
        ])
        pass += 1
        if pass < 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.start() }
        } else {
            let data = try? JSONSerialization.data(withJSONObject: ["refreshMs": refresh, "passes": results],
                                                   options: [.prettyPrinted, .sortedKeys])
            try? data?.write(to: output)
            NSApp.terminate(nil)
        }
    }

    private static func itemCount(_ cv: NSCollectionView) -> Int {
        (0..<cv.numberOfSections).reduce(0) { $0 + cv.numberOfItems(inSection: $1) }
    }

    /// Memory the app is charged for (what Activity Monitor shows), in bytes.
    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
