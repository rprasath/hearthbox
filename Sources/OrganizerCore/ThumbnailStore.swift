import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The two thumbnail sizes kept on disk.
public enum ThumbnailSize: String, CaseIterable, Sendable {
    /// Grid cells (sharp up to about 160 pt wide on a Retina screen).
    case grid
    /// Large cells and quick previews.
    case large

    public var maxPixel: Int {
        switch self {
        case .grid: return 320
        case .large: return 1024
        }
    }

    /// The smallest stored size that is sharp at `pixels` (nil when it needs a full decode).
    public static func fitting(pixels: Int) -> ThumbnailSize? {
        if pixels <= ThumbnailSize.grid.maxPixel { return .grid }
        if pixels <= ThumbnailSize.large.maxPixel { return .large }
        return nil
    }
}

/// Thumbnails cached on disk in `<data>/Thumbnails/<aa>/<key>-<size>.jpg`.
///
/// The key is a hash of the file's path, size and modified date, so an edited file gets a new
/// thumbnail and the old one is removed by `prune`. Files are trimmed oldest-used first when the
/// cache grows past `limitBytes`. Only the cache's own files are ever written or deleted.
public struct ThumbnailStore: Sendable {
    public static let defaultLimitBytes: Int64 = 2 * 1024 * 1024 * 1024

    public let directory: URL
    public var limitBytes: Int64

    public init(directory: URL, limitBytes: Int64 = ThumbnailStore.defaultLimitBytes) {
        self.directory = directory
        self.limitBytes = limitBytes
    }

    /// `<data>/Thumbnails`.
    public static func standard(dataDirectory: URL = LibraryConfig.supportDirectory) -> ThumbnailStore {
        ThumbnailStore(directory: dataDirectory.appendingPathComponent("Thumbnails", isDirectory: true))
    }

    // MARK: Keys

    /// Hex SHA-256 of path, size and modified time (to the millisecond).
    public static func key(path: String, size: Int64, modified: Date) -> String {
        let ms = Int64((modified.timeIntervalSince1970 * 1000).rounded())
        let digest = SHA256.hash(data: Data("\(path)\u{0}\(size)\u{0}\(ms)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func key(for file: IndexedFile) -> String {
        key(path: file.path, size: file.size, modified: file.modified)
    }

    public func url(forKey key: String, size: ThumbnailSize) -> URL {
        directory.appendingPathComponent(String(key.prefix(2)), isDirectory: true)
            .appendingPathComponent("\(key)-\(size.rawValue).jpg")
    }

    public func url(for file: IndexedFile, size: ThumbnailSize) -> URL {
        url(forKey: Self.key(for: file), size: size)
    }

    public func has(_ file: IndexedFile, size: ThumbnailSize) -> Bool {
        FileManager.default.fileExists(atPath: url(for: file, size: size).path)
    }

    // MARK: Reading and writing

    /// The cached thumbnail, decoded and ready to draw, or nil if it is not on disk.
    /// Marks it as recently used (at most once an hour, to keep writes down).
    public func cached(_ file: IndexedFile, size: ThumbnailSize, now: Date = Date()) -> CGImage? {
        let u = url(for: file, size: size)
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
              let lazy = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              let img = Self.decoded(lazy)
        else { return nil }
        if let used = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date,
           now.timeIntervalSince(used) > 3600 {
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: u.path)
        }
        return img
    }

    /// A bitmap copy, so the screen never has to decode the JPEG on the main thread when it
    /// first draws it (that stalled scrolling by up to a second).
    public static func decoded(_ image: CGImage) -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }

    /// The cached thumbnail, or a new one made from the original file and saved.
    public func image(_ file: IndexedFile, size: ThumbnailSize) -> CGImage? {
        if let hit = cached(file, size: size) { return hit }
        return generate(file, size: size)
    }

    /// Makes the thumbnail from the original and saves it. Returns nil if the original can't be read.
    @discardableResult
    public func generate(_ file: IndexedFile, size: ThumbnailSize) -> CGImage? {
        // Reading a photo that is only in iCloud would download it: no thumbnail until it is on the Mac.
        if file.inCloud || CloudFiles.isEvicted(path: file.path) { return nil }
        guard let img = PhotoMetadata.thumbnail(of: file.url, maxPixel: size.maxPixel) else { return nil }
        try? write(img, to: url(for: file, size: size))
        return img
    }

    func write(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tmp)
            throw CocoaError(.fileWriteUnknown)
        }
        _ = try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }

    // MARK: Housekeeping

    public struct Entry: Sendable {
        public let url: URL
        public let key: String
        public let bytes: Int64
        public let lastUsed: Date
    }

    /// Every thumbnail on disk.
    public func entries() -> [Entry] {
        guard let e = FileManager.default.enumerator(at: directory,
                                                     includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [Entry] = []
        for case let u as URL in e {
            guard u.pathExtension == "jpg",
                  let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  v.isRegularFile == true else { continue }
            let name = u.deletingPathExtension().lastPathComponent
            let key = name.split(separator: "-").first.map(String.init) ?? name
            out.append(Entry(url: u, key: key, bytes: Int64(v.fileSize ?? 0), lastUsed: v.contentModificationDate ?? .distantPast))
        }
        return out
    }

    public func totalBytes() -> Int64 { entries().reduce(0) { $0 + $1.bytes } }

    /// Deletes least-recently-used thumbnails until the cache is at most 90% of `limitBytes`.
    /// Returns bytes freed.
    @discardableResult
    public func trim() -> Int64 {
        var all = entries()
        var total = all.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > limitBytes else { return 0 }
        let target = limitBytes / 10 * 9
        all.sort { $0.lastUsed < $1.lastUsed }
        var freed: Int64 = 0
        for entry in all where total > target {
            if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                total -= entry.bytes
                freed += entry.bytes
            }
        }
        return freed
    }

    /// Deletes thumbnails of files no longer in the index (or changed since). Returns how many.
    @discardableResult
    public func prune(keeping files: [IndexedFile]) -> Int {
        let valid = Set(files.map(Self.key(for:)))
        var removed = 0
        for entry in entries() where !valid.contains(entry.key) {
            if (try? FileManager.default.removeItem(at: entry.url)) != nil { removed += 1 }
        }
        return removed
    }

    /// Prune, then trim. Run now and then off the main thread.
    public func maintain(index: FileIndex) {
        if let photos = try? index.files(kind: .photo) { prune(keeping: photos) }
        trim()
    }
}

/// Makes grid thumbnails ahead of time, a batch at a time, for the background queue.
public final class ThumbnailPregenerator: @unchecked Sendable {
    private let store: ThumbnailStore
    private let index: FileIndex
    private let lock = NSLock()
    private var pending: [IndexedFile]?
    private var total = 0

    public init(store: ThumbnailStore, index: FileIndex) {
        self.store = store
        self.index = index
    }

    /// Photos still without a grid thumbnail. Looks at the disk the first time only.
    public func remaining() -> (done: Int, total: Int) {
        lock.lock(); defer { lock.unlock() }
        load()
        return (total - (pending?.count ?? 0), total)
    }

    /// Like `remaining`, but nil until the list was loaded (never touches the disk).
    public func remainingIfKnown() -> (done: Int, total: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let pending else { return nil }
        return (total - pending.count, total)
    }

    /// Makes up to `limit` thumbnails. Returns how many photos it handled (0 when finished).
    /// Stops for good when the cache is full, so it never trims what it just made.
    public func step(limit: Int) -> Int {
        lock.lock()
        load()
        let batch = Array((pending ?? []).suffix(limit))
        pending?.removeLast(batch.count)
        lock.unlock()
        for file in batch where !store.has(file, size: .grid) {
            store.generate(file, size: .grid)
        }
        return batch.count
    }

    /// Forgets the list, so new photos are picked up on the next step.
    public func reset() {
        lock.lock(); pending = nil; lock.unlock()
    }

    private func load() {
        guard pending == nil else { return }
        let photos = (try? index.files(kind: .photo)) ?? []
        total = photos.count
        // Newest last, so `suffix` takes the newest first: they are at the top of the grid.
        // Other copies of a photo processed once (step 7) get their thumbnail when shown.
        let skip = (try? ProcessOnce.skipped(index)) ?? []
        let missing = photos.filter { !$0.inCloud && !skip.contains($0.path) && !store.has($0, size: .grid) }
        pending = store.totalBytes() >= store.limitBytes ? [] : missing
    }
}
