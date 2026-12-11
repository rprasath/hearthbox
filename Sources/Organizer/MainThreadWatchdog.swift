import Foundation

/// For tests and debugging only: started with `HEARTHBOX_WATCHDOG=<log file>`. A background thread
/// checks the main thread every 100 ms and writes a line for every time it was blocked for longer
/// than 250 ms (and the longest block when the app quits), so a freeze can be measured.
final class MainThreadWatchdog: @unchecked Sendable {
    static func startIfEnabled() {
        guard let out = ProcessInfo.processInfo.environment["HEARTHBOX_WATCHDOG"], !out.isEmpty else { return }
        let w = MainThreadWatchdog(output: URL(fileURLWithPath: out))
        shared = w
        Thread.detachNewThread { w.run() }
    }

    nonisolated(unsafe) private static var shared: MainThreadWatchdog?
    private let output: URL
    private let lock = NSLock()
    private var lastPong = Date()
    private var longest: TimeInterval = 0
    private var blocks = 0

    private init(output: URL) {
        self.output = output
        FileManager.default.createFile(atPath: output.path, contents: Data("watchdog started \(Date())\n".utf8))
    }

    private func run() {
        var blockedSince: Date?
        while true {
            Thread.sleep(forTimeInterval: 0.1)
            DispatchQueue.main.async { self.lock.withLock { self.lastPong = Date() } }
            let gap = Date().timeIntervalSince(lock.withLock { lastPong })
            if gap > 0.35 {   // 100 ms tick + 250 ms
                if blockedSince == nil { blockedSince = Date().addingTimeInterval(-gap) }
            } else if let since = blockedSince {
                let d = Date().timeIntervalSince(since)
                blockedSince = nil
                blocks += 1
                longest = max(longest, d)
                write(String(format: "%@ main thread blocked %.0f ms (blocks %d, longest %.0f ms)\n",
                             "\(since)", d * 1000, blocks, longest * 1000))
            }
        }
    }

    private func write(_ s: String) {
        guard let h = try? FileHandle(forWritingTo: output) else { return }
        h.seekToEndOfFile()
        h.write(Data(s.utf8))
        try? h.close()
    }
}
