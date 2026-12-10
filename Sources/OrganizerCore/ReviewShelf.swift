import Foundation

/// One file parked in a Review folder.
public struct ReviewItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    /// Why it was parked: the subfolder ("Duplicates", "Similar shots", "Cleanup › Screenshots"…).
    public let reason: String
    public let size: Int64
    /// When Hearthbox parked it (from the moves journal), else when it arrived in the folder.
    public let parkedAt: Date
    /// Where it was before, from the moves journal. Nil when unknown: it cannot be restored automatically.
    public let originalPath: String?
    public var name: String { (path as NSString).lastPathComponent }

    public init(path: String, reason: String, size: Int64, parkedAt: Date, originalPath: String?) {
        self.path = path
        self.reason = reason
        self.size = size
        self.parkedAt = parkedAt
        self.originalPath = originalPath
    }
}

/// The Review screen's logic: list what is parked, restore it, or move it to the Trash.
public enum ReviewShelf {
    /// Subfolder for extra duplicate copies.
    public static let duplicates = "Duplicates"
    public static let autoTrashDays = 30.0

    /// The reason for a file at `relativePath` inside a Review folder. The legacy folder held
    /// duplicates at the top level, so anything not in a known reason folder there is a duplicate.
    /// Folder photos that are also in the Apple Photos library.
    public static let alreadyInPhotos = "Already in Photos"

    public static func reason(forRelativePath rel: String, legacy: Bool, known: Set<String> = knownReasons) -> String {
        let parts = rel.split(separator: "/").map(String.init)
        guard parts.count > 1 else { return legacy ? duplicates : "Other" }
        let first = parts[0]
        if first == "Cleanup", parts.count > 2 { return "Cleanup › \(parts[1])" }
        if legacy && !known.contains(first) { return duplicates }
        return first
    }

    /// Reason folders Hearthbox makes (the legacy folder mixes them with duplicates' own folders).
    public static var knownReasons: Set<String> {
        Set([duplicates, "Cleanup", "Similar shots", "Removed from library", alreadyInPhotos, "Automations"] + FreeUpKind.allCases.map(\.title))
    }

    /// Every file parked in `roots` (missing roots are skipped), newest first. A package (an app,
    /// an .rtfd) counts as one item.
    public static func items(roots: [String], index: FileIndex) -> [ReviewItem] {
        let mover = FileMover(index: index)
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .fileSizeKey,
                                      .addedToDirectoryDateKey, .contentModificationDateKey]
        var out: [ReviewItem] = []
        for root in roots where fm.fileExists(atPath: root) {
            let legacy = (root as NSString).lastPathComponent == ReviewFolder.legacyName
            guard let walker = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys,
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                             errorHandler: { _, _ in true }) else { continue }
            let rootPath = URL(fileURLWithPath: root).standardizedFileURL.path
            for case let url as URL in walker {
                guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if v.isDirectory == true && v.isPackage != true { continue }
                let path = url.standardizedFileURL.path
                let rel = path.hasPrefix(rootPath + "/") ? String(path.dropFirst(rootPath.count + 1)) : url.lastPathComponent
                let original = (try? mover.originalPath(of: path)) ?? nil
                let parked = ((try? mover.movedAt(path)) ?? nil) ?? v.addedToDirectoryDate ?? v.contentModificationDate ?? Date()
                out.append(ReviewItem(path: path, reason: reason(forRelativePath: rel, legacy: legacy), size: Int64(v.fileSize ?? 0),
                                      parkedAt: parked, originalPath: original))
            }
        }
        return out.sorted { $0.parkedAt > $1.parkedAt }
    }

    /// Moves that put items back where they were. Items with no known original place are left out.
    /// (The mover picks "name (2)" if something else has taken the old name since.)
    public static func restoreMoves(_ items: [ReviewItem]) -> [PlannedMove] {
        items.compactMap { i in i.originalPath.map { PlannedMove(from: i.path, to: $0) } }
    }

    /// Items parked longer than `days` ago.
    public static func expired(_ items: [ReviewItem], now: Date = Date(), days: Double = autoTrashDays) -> [ReviewItem] {
        items.filter { now.timeIntervalSince($0.parkedAt) > days * 86_400 }
    }

    /// Moves items to the Trash (Finder's Put Back still works) and forgets them in the index.
    /// Returns the paths that could not be moved.
    @discardableResult
    public static func trash(_ items: [ReviewItem], index: FileIndex,
                             trashItem: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> [String] {
        var failed: [String] = []
        for i in items {
            do {
                try trashItem(URL(fileURLWithPath: i.path))
                try? index.remove(path: i.path)
            } catch {
                failed.append(i.path)
            }
        }
        return failed
    }
}
