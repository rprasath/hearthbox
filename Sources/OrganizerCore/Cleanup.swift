import Foundation

// MARK: Downloads & Desktop clean-up

public enum CleanupKind: String, CaseIterable, Sendable {
    /// .dmg / .pkg / .zip older than 30 days: the app is installed, the installer is clutter.
    case oldInstaller
    case screenshot
    /// Not opened or changed for over a year.
    case untouched

    public var label: String {
        switch self {
        case .oldInstaller: return "Old installers and archives"
        case .screenshot: return "Screenshots"
        case .untouched: return "Not touched for over a year"
        }
    }
}

public struct CleanupCandidate: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public var path: String
    public var kind: CleanupKind
    public var size: Int64
    public var modified: Date
    public var lastOpened: Date?
    public var name: String { (path as NSString).lastPathComponent }
    public var fileKind: FileKind { FileKind(fileExtension: (path as NSString).pathExtension) }
}

/// Finds clutter in folders like Downloads and Desktop. It only lists; moving to the Review
/// folder or into the library happens after the user approves the plan (and can be undone).
public struct CleanupScanner: Sendable {
    public static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "zip", "xip", "iso", "tar", "gz", "tgz", "rar", "7z"]
    public static let installerAgeDays = 30.0
    public static let untouchedAgeDays = 365.0

    public init() {}

    public func scan(folders: [URL], now: Date = Date()) -> [CleanupCandidate] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .fileSizeKey,
                                      .contentModificationDateKey, .contentAccessDateKey]
        var out: [CleanupCandidate] = []
        for folder in folders {
            guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                              errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in walker {
                guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if v.isDirectory == true {
                    if Scanner.skippedFolderNames.contains(url.lastPathComponent) { walker.skipDescendants() }
                    // An app bundle left in Downloads is a package: judge it as one item.
                    if v.isPackage != true { continue }
                }
                let size = Int64(v.fileSize ?? 0)
                let modified = v.contentModificationDate ?? now
                if let kind = Self.classify(name: url.lastPathComponent, modified: modified, lastOpened: v.contentAccessDate, now: now) {
                    out.append(CleanupCandidate(path: url.standardizedFileURL.path, kind: kind, size: size,
                                                modified: modified, lastOpened: v.contentAccessDate))
                }
            }
        }
        return out.sorted { $0.size > $1.size }
    }

    /// Decides whether a file is clutter, and which kind. Installers win over the other kinds.
    public static func classify(name: String, modified: Date, lastOpened: Date?, now: Date) -> CleanupKind? {
        let ext = (name as NSString).pathExtension.lowercased()
        let age = now.timeIntervalSince(modified) / 86_400
        if installerExtensions.contains(ext) && age > installerAgeDays { return .oldInstaller }
        if isScreenshot(name) { return .screenshot }
        let touched = max(modified, lastOpened ?? modified)
        if now.timeIntervalSince(touched) / 86_400 > untouchedAgeDays { return .untouched }
        return nil
    }

    public static func isScreenshot(_ name: String) -> Bool {
        let n = name.lowercased()
        let ext = (n as NSString).pathExtension
        guard FileKind(fileExtension: ext) == .photo || ext == "mov" else { return false }
        return n.hasPrefix("screenshot") || n.hasPrefix("screen shot") || n.hasPrefix("screen recording")
            || n.hasPrefix("cleanshot") || n.hasPrefix("capture d") || n.hasPrefix("bildschirmfoto")
    }

    /// Moves that park candidates in `<review>/Cleanup/<kind>/`.
    public static func reviewMoves(_ items: [CleanupCandidate], reviewRoot: String) -> [PlannedMove] {
        var taken = Set<String>()
        return items.map { c in
            let target = (reviewRoot as NSString).appendingPathComponent("Cleanup/\(c.kind.label)/\(c.name)")
            let dest = FileMover.freePath(target, taken: taken)
            taken.insert(dest)
            return PlannedMove(from: c.path, to: dest)
        }
    }

    /// Moves that sort photos, videos and documents into the library: photos and videos by
    /// year/month, screenshots into Screenshots/<year>, documents into "Needs your call" for the
    /// AI to suggest a topic. Installers and other files are left out.
    public static func libraryMoves(_ items: [CleanupCandidate], photoRoot: String?, documentRoot: String?,
                                    videoRoot: String? = nil, calendar: Calendar = .current) -> [PlannedMove] {
        let ym = DateFormatter(); ym.dateFormat = "yyyy-MM"; ym.calendar = calendar; ym.timeZone = calendar.timeZone
        var taken = Set<String>()
        return items.compactMap { c in
            let year = calendar.component(.year, from: c.modified)
            let folder: String?
            switch (c.kind, c.fileKind) {
            case (.oldInstaller, _): folder = nil
            case (.screenshot, _): folder = photoRoot.map { "\($0)/Screenshots/\(year)" }
            case (_, .photo): folder = photoRoot.map { "\($0)/\(year)/\(ym.string(from: c.modified))" }
            case (_, .video): folder = (videoRoot ?? photoRoot).map { "\($0)/\(year)/\(ym.string(from: c.modified))" }
            case (_, .document): folder = documentRoot.map { "\($0)/\(Topics.needsYourCall)" }
            default: folder = nil
            }
            guard let folder else { return nil }
            let dest = FileMover.freePath("\(folder)/\(c.name)", taken: taken)
            taken.insert(dest)
            return PlannedMove(from: c.path, to: dest)
        }
    }
}

// MARK: Disk space

public struct SpaceReport: Sendable {
    public struct Item: Identifiable, Hashable, Sendable {
        public var id: String { path }
        public var path: String
        public var size: Int64
        public var count: Int
        public var name: String { (path as NSString).lastPathComponent }
    }

    public var photos: Int64 = 0
    public var videos: Int64 = 0
    public var documents: Int64 = 0
    /// Installers and archives found by the clean-up scan (they are not in the index).
    public var installers: Int64 = 0
    public var largestFiles: [Item] = []
    public var largestFolders: [Item] = []
    public var duplicateBytes: Int64 = 0
    public var cleanupBytes: Int64 = 0
    public var total: Int64 { photos + videos + documents + installers }
    /// Space that could be freed: extra duplicate copies plus clean-up candidates (counted once).
    public var freeable: Int64 { duplicateBytes + cleanupBytes }

    public static func make(files: [IndexedFile], duplicates: [DuplicateGroup], cleanup: [CleanupCandidate],
                            top: Int = 25) -> SpaceReport {
        var r = SpaceReport()
        var folders: [String: (Int64, Int)] = [:]
        for f in files {
            switch f.kind {
            case .photo: r.photos += f.size
            case .video: r.videos += f.size
            case .document: r.documents += f.size
            case .other: break
            }
            let dir = (f.path as NSString).deletingLastPathComponent
            folders[dir, default: (0, 0)].0 += f.size
            folders[dir, default: (0, 0)].1 += 1
        }
        r.largestFiles = files.sorted { $0.size > $1.size }.prefix(top).map { Item(path: $0.path, size: $0.size, count: 1) }
        r.largestFolders = folders.map { Item(path: $0.key, size: $0.value.0, count: $0.value.1) }
            .sorted { $0.size > $1.size }.prefix(top).map { $0 }
        let duplicatePaths = Set(duplicates.flatMap(\.extras).map(\.path))
        r.duplicateBytes = duplicates.reduce(0) { $0 + $1.reclaimableBytes }
        r.installers = cleanup.filter { $0.kind == .oldInstaller }.reduce(0) { $0 + $1.size }
        r.cleanupBytes = cleanup.filter { !duplicatePaths.contains($0.path) }.reduce(0) { $0 + $1.size }
        return r
    }
}

// MARK: Duplicates of every kind

extension DuplicateFinder {
    /// Exact copies (same fingerprint) among documents, videos and any other indexed files, plus the
    /// photo groups (which also catch the same photo at another quality).
    public func findAllGroups(in files: [IndexedFile]) -> [DuplicateGroup] {
        let photos = files.filter { $0.kind == .photo }
        var groups = findGroups(in: photos, context: files)
        let grouped = AssetGroups.groupedPaths(in: files)
        let others = files.filter { $0.kind != .photo && !$0.sha256.isEmpty && !$0.inCloud && $0.size > 0 }
        for (_, same) in Dictionary(grouping: others, by: \.sha256) where same.count > 1 {
            var ranked = Self.rank(same)
            // Keep the Live Photo movie that sits next to its photo; park the loose copy.
            if let i = ranked.firstIndex(where: { grouped.contains($0.path) }), i > 0 { ranked.insert(ranked.remove(at: i), at: 0) }
            groups.append(DuplicateGroup(kind: .exact, keep: ranked[0], extras: Array(ranked.dropFirst())))
        }
        return groups.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }
}

extension DuplicateGroup {
    public var fileKind: FileKind { keep.kind }
}

// MARK: Plan preview

/// A plain-English summary of a set of changes, shown before anything happens.
public struct PlanSummary: Sendable, Equatable {
    public var headline: String
    public var lines: [String]
    public var moveCount: Int
    public var renameCount: Int
    public var tagCount: Int

    /// e.g. "Move 214 photos from Downloads to Photos/2024 · Rename 12 files · Tag 40 files with Amma".
    public static func make(_ moves: [PlannedMove], libraryRoot: String? = nil, maxLines: Int = 6) -> PlanSummary {
        var groups: [String: Int] = [:]
        var order: [String] = []
        var renames = 0
        var tags: [String: Int] = [:]
        var tagged = 0
        func note(_ key: String) { if groups[key] == nil { order.append(key) }; groups[key, default: 0] += 1 }

        for m in moves {
            let fromDir = (m.from as NSString).deletingLastPathComponent
            let toDir = (m.to as NSString).deletingLastPathComponent
            if fromDir != toDir {
                let kind = FileKind(fileExtension: (m.from as NSString).pathExtension)
                note("move|\(kind.rawValue)|\((fromDir as NSString).lastPathComponent)|\(shortFolder(toDir, libraryRoot: libraryRoot))")
            }
            if m.isRename { renames += 1 }
            if !m.addTags.isEmpty { tagged += 1 }
            for t in m.addTags { tags[t, default: 0] += 1 }
        }

        var lines: [String] = order.sorted { groups[$0]! > groups[$1]! }.map { key in
            let p = key.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let n = groups[key]!
            return "Move \(n.formatted()) \(noun(FileKind(rawValue: p[1]) ?? .other, n)) from \(p[2]) to \(p[3])"
        }
        if renames > 0 { lines.append("Rename \(renames.formatted()) \(renames == 1 ? "file" : "files")") }
        for (t, n) in tags.sorted(by: { $0.value > $1.value }) {
            lines.append("Tag \(n.formatted()) \(n == 1 ? "file" : "files") with \(t)")
        }
        if lines.isEmpty { lines = ["Nothing to change"] }
        var shown = Array(lines.prefix(maxLines))
        if lines.count > maxLines { shown.append("…and \(lines.count - maxLines) more") }
        let moved = moves.filter { (($0.from as NSString).deletingLastPathComponent) != (($0.to as NSString).deletingLastPathComponent) }.count
        return PlanSummary(headline: shown.prefix(3).joined(separator: " · "), lines: shown,
                           moveCount: moved, renameCount: renames, tagCount: tagged)
    }

    /// The destination folder relative to the library ("Photos/2024"), or its last two parts.
    static func shortFolder(_ dir: String, libraryRoot: String?) -> String {
        if let root = libraryRoot, dir.hasPrefix(root + "/") {
            let rel = String(dir.dropFirst(root.count + 1)).split(separator: "/")
            return rel.prefix(2).joined(separator: "/")
        }
        let parts = dir.split(separator: "/")
        return parts.suffix(2).joined(separator: "/")
    }

    static func noun(_ kind: FileKind, _ n: Int) -> String {
        switch kind {
        case .photo: return n == 1 ? "photo" : "photos"
        case .video: return n == 1 ? "video" : "videos"
        case .document: return n == 1 ? "document" : "documents"
        case .other: return n == 1 ? "file" : "files"
        }
    }
}
