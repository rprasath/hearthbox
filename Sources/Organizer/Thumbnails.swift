import AppKit
import OrganizerCore
import SwiftUI

/// Thumbnails: memory first, then the disk cache (`ThumbnailStore`), then the original file.
/// Decoding runs off the main thread; at most a few decodes run at once so fast scrolling
/// can't flood the machine, and work for cells that scrolled away is cancelled.
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()

    let store: ThumbnailStore
    private let memory = NSCache<NSString, NSImage>()
    private let gate = AsyncGate(limit: max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
    private let lock = NSLock()
    private var prefetches: [String: Task<Void, Never>] = [:]

    init(store: ThumbnailStore = .standard()) {
        self.store = store
        memory.totalCostLimit = 160 * 1024 * 1024   // decoded pixels, about 500 grid thumbnails (a few screens)
    }

    private static func memoryKey(_ file: IndexedFile, _ maxPixel: Int) -> NSString {
        "\(maxPixel):\(file.path):\(file.size):\(file.modified.timeIntervalSince1970)" as NSString
    }

    /// The image if it is already decoded in memory (no waiting).
    func cachedImage(for file: IndexedFile, maxPixel: Int) -> NSImage? {
        memory.object(forKey: Self.memoryKey(file, maxPixel))
    }

    func image(for file: IndexedFile, maxPixel: Int, priority: TaskPriority = .userInitiated) async -> NSImage? {
        let key = Self.memoryKey(file, maxPixel)
        if let hit = memory.object(forKey: key) { return hit }
        await gate.enter()
        let result = await load(file, maxPixel: maxPixel, key: key, priority: priority)
        await gate.leave()
        return result
    }

    private func load(_ file: IndexedFile, maxPixel: Int, key: NSString, priority: TaskPriority) async -> NSImage? {
        if Task.isCancelled { return nil }
        if let hit = memory.object(forKey: key) { return hit }
        let store = self.store
        let cg: CGImage? = await Task.detached(priority: priority) {
            if let size = ThumbnailSize.fitting(pixels: maxPixel) { return store.image(file, size: size) }
            return PhotoMetadata.thumbnail(of: file.url, maxPixel: maxPixel)
        }.value
        guard let cg else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        memory.setObject(img, forKey: key, cost: cg.width * cg.height * 4)
        return img
    }

    // MARK: Prefetching (warms thumbnails just ahead of scrolling)

    func prefetch(_ files: [IndexedFile], maxPixel: Int) {
        lock.lock(); defer { lock.unlock() }
        for f in files {
            let key = Self.memoryKey(f, maxPixel)
            guard prefetches[key as String] == nil, memory.object(forKey: key) == nil else { continue }
            prefetches[key as String] = Task(priority: .utility) { [weak self] in
                _ = await self?.image(for: f, maxPixel: maxPixel, priority: .utility)
                self?.finishPrefetch(key as String)
            }
        }
    }

    func cancelPrefetch(_ files: [IndexedFile], maxPixel: Int) {
        lock.lock(); defer { lock.unlock() }
        for f in files {
            prefetches.removeValue(forKey: Self.memoryKey(f, maxPixel) as String)?.cancel()
        }
    }

    private func finishPrefetch(_ key: String) {
        lock.lock(); prefetches.removeValue(forKey: key); lock.unlock()
    }
}

/// Lets at most `limit` callers through at once; the rest wait in order.
actor AsyncGate {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func enter() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}

struct Thumbnail: View {
    let file: IndexedFile
    var maxPixel: Int = 320
    var contentMode: ContentMode = .fill
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(nsColor: .quaternaryLabelColor))
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else if file.inCloud {
                // Only in iCloud: Hearthbox does not download it to make a thumbnail.
                Image(systemName: "icloud").font(.title2).foregroundStyle(.secondary)
            }
        }
        .overlay(alignment: .topTrailing) {
            if file.inCloud {
                Image(systemName: "icloud.fill").font(.caption2).foregroundStyle(.white)
                    .padding(3).background(.black.opacity(0.45), in: Circle()).padding(4)
                    .help("In iCloud: this file's content is not on your Mac. Hearthbox knows it by name, size and date only and does not download it.")
            }
        }
        .clipped()
        .task(id: file.path) { image = await ThumbnailCache.shared.image(for: file, maxPixel: maxPixel) }
        .accessibilityLabel(Text(file.name))
    }
}
