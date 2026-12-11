import AppKit

/// For tests only: started with `HEARTHBOX_SNAPSHOT=<folder>`. Every 3 seconds the main window
/// is drawn into `<folder>/window.png`, so a test run can be checked without screen recording.
@MainActor
enum WindowSnapshot {
    static var enabled: Bool { !(ProcessInfo.processInfo.environment["HEARTHBOX_SNAPSHOT"] ?? "").isEmpty }

    static func startIfEnabled() {
        guard let dir = ProcessInfo.processInfo.environment["HEARTHBOX_SNAPSHOT"], !dir.isEmpty else { return }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { save(to: dir) }
        }
    }

    static func save(to dir: String) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.height > 300 }),
              let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/window.png"))
    }
}
