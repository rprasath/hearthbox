import CoreServices
import Foundation

/// One change FSEvents reported.
public struct WatchEvent: Sendable, Equatable {
    public var path: String
    public var isDirectory: Bool
    /// The kernel or the event daemon dropped events below this folder: walk it again.
    public var mustRescan: Bool
    public var id: UInt64

    public init(path: String, isDirectory: Bool = false, mustRescan: Bool = false, id: UInt64 = 0) {
        self.path = path
        self.isDirectory = isDirectory
        self.mustRescan = mustRescan
        self.id = id
    }
}

/// What to bring up to date in the index after watcher events: a file or folder, in a root.
public struct WatchAction: Hashable, Sendable {
    public var root: String
    public var path: String
    public var isFolder: Bool
    public init(root: String, path: String, isFolder: Bool) {
        self.root = root
        self.path = path
        self.isFolder = isFolder
    }
}

/// Turns watcher events into the smallest set of paths to look at again. Pure (no disk access),
/// so the rules are tested: which root a path belongs to, what is ignored, and how events coalesce.
public struct FolderWatchPlanner: Sendable {
    /// Bundles the scanner never enters. Changes inside them (an app updating itself, the Photos
    /// library writing thumbnails) are ignored without looking at the disk.
    public static let packageExtensions: Set<String> = [
        "app", "photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle",
        "bundle", "framework", "plugin", "kext", "xcodeproj", "xcworkspace", "xcarchive", "playground",
        "lrdata", "lrlibrary", "aplibrary", "logicx", "band", "sparsebundle", "dSYM",
    ]
    /// Files still being downloaded or written: they are looked at once they get their real name.
    public static let partialExtensions: Set<String> = ["crdownload", "part", "partial", "download", "tmp", "opdownload"]

    public var roots: [String]
    /// Absolute folders never looked at: the backup copy, the Review folders.
    public var excluded: Set<String>
    public var homePath: String
    /// Real location → the root as the index spells it, for roots reached through a symlink
    /// (FSEvents reports real paths: /private/tmp/… for /tmp/…).
    var aliases: [(real: String, root: String)]

    public init(roots: [String], excluded: Set<String>,
                homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
                resolve: (String) -> String = FolderWatchPlanner.realPath) {
        self.roots = roots.map { ($0 as NSString).standardizingPath }
        self.excluded = Set(excluded.map { ($0 as NSString).standardizingPath })
        self.homePath = homePath
        aliases = self.roots.compactMap { root in
            let real = resolve(root)
            return real != root ? (real, root) : nil
        }
    }

    /// The path with every symlink resolved, as the kernel reports it (realpath: "/tmp/x" is
    /// "/private/tmp/x"; Foundation's resolvingSymlinksInPath strips "/private" again).
    public static func realPath(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }

    /// The event path spelled the way the index spells it.
    func indexPath(_ path: String) -> String {
        for a in aliases.sorted(by: { $0.real.count > $1.real.count }) where path == a.real || path.hasPrefix(a.real + "/") {
            return a.root + path.dropFirst(a.real.count)
        }
        return path
    }

    /// The deepest root containing `path` (nested chosen folders are scanned as their own root).
    public func root(of path: String) -> String? {
        roots.filter { path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/") }.max { $0.count < $1.count }
    }

    /// True for paths whose changes never matter to the library.
    public func ignores(_ path: String, root: String) -> Bool {
        if excluded.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
        let rel = path == root ? [] : path.dropFirst(root == "/" ? 1 : root.count + 1).split(separator: "/").map(String.init)
        for (i, name) in rel.enumerated() {
            if name.hasPrefix(".") { return true }
            let ext = (name as NSString).pathExtension.lowercased()
            if Self.packageExtensions.contains(ext) || Self.packageExtensions.contains((name as NSString).pathExtension) { return true }
            let isLast = i == rel.count - 1
            if isLast && Self.partialExtensions.contains(ext) { return true }
            // Folder names the scanner skips, wherever they are (only folders: a file may be called "Cache").
            if !isLast && Scanner.skippedFolderNames.contains(name) { return true }
            if i == 0 && Scanner.skippedTopLevelNames.contains(name) && (root == homePath || root == "/" || Scanner.isVolumeRoot(root)) {
                return true
            }
        }
        return false
    }

    /// A change inside a Pages/Keynote/Numbers package is a change to the package (one document).
    static func documentPackage(containing path: String) -> String? {
        var p = path
        var found: String?
        while p != "/" && !p.isEmpty {
            if DocumentPackages.extensions.contains((p as NSString).pathExtension.lowercased()) { found = p }
            p = (p as NSString).deletingLastPathComponent
        }
        return found
    }

    /// The paths to look at again, folders first; a path inside a folder that is walked anyway is dropped.
    public func actions(for events: [WatchEvent]) -> [WatchAction] {
        var folders: [String: WatchAction] = [:]
        var files: [String: WatchAction] = [:]
        for e in events {
            var path = e.path
            if path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            path = indexPath(path)
            guard let root = root(of: path), !ignores(path, root: root) else { continue }
            if let pkg = Self.documentPackage(containing: path), pkg != root {
                files[pkg] = WatchAction(root: root, path: pkg, isFolder: false)
            } else if e.mustRescan || e.isDirectory {
                folders[path] = WatchAction(root: root, path: path, isFolder: true)
            } else {
                files[path] = WatchAction(root: root, path: path, isFolder: false)
            }
        }
        // Keep only the outermost folders of each root.
        let sortedFolders = folders.values.sorted { $0.path.count < $1.path.count }
        var kept: [WatchAction] = []
        for f in sortedFolders where !kept.contains(where: { $0.root == f.root && Self.isInside(f.path, $0.path) }) { kept.append(f) }
        let keptFiles = files.values.filter { file in !kept.contains { $0.root == file.root && Self.isInside(file.path, $0.path) } }
            .sorted { $0.path < $1.path }
        return kept.sorted { $0.path < $1.path } + keptFiles
    }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/")
    }
}

/// Watches folders with FSEvents (file-level events, coalesced over a few seconds) and hands the
/// changes to `handler` on a private queue. Stop it to pause; start again from `lastEventID`
/// to receive what changed in between.
public final class FolderWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable ([WatchEvent]) -> Void
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "hearthbox.folderwatcher", qos: .utility)
    private let handler: Handler
    private let lock = NSLock()
    private var _lastEventID: UInt64?
    public let paths: [String]
    public let latency: TimeInterval

    /// The newest event received, to resume from after a pause (nil before the first).
    public var lastEventID: UInt64? { lock.lock(); defer { lock.unlock() }; return _lastEventID }
    public var isRunning: Bool { stream != nil }

    public init(paths: [String], latency: TimeInterval = 5, handler: @escaping Handler) {
        self.paths = paths
        self.latency = latency
        self.handler = handler
    }

    deinit { stop() }

    /// Starts watching. `since` replays changes after that event (from a pause); nil means from now.
    @discardableResult
    public func start(since: UInt64? = nil) -> Bool {
        guard stream == nil, !paths.isEmpty else { return false }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, ids in
            guard let info else { return }
            let me = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as? [String] ?? []
            var events: [WatchEvent] = []
            for i in 0..<min(count, paths.count) {
                let f = Int(flags[i])
                func has(_ flag: Int) -> Bool { f & flag != 0 }
                if has(kFSEventStreamEventFlagHistoryDone) { continue }
                let mustRescan = has(kFSEventStreamEventFlagMustScanSubDirs) || has(kFSEventStreamEventFlagRootChanged)
                    || has(kFSEventStreamEventFlagKernelDropped) || has(kFSEventStreamEventFlagUserDropped)
                events.append(WatchEvent(path: paths[i], isDirectory: has(kFSEventStreamEventFlagItemIsDir),
                                         mustRescan: mustRescan, id: ids[i]))
            }
            if count > 0 {
                me.lock.lock()
                me._lastEventID = max(me._lastEventID ?? 0, ids[count - 1])
                me.lock.unlock()
            }
            if !events.isEmpty { me.handler(events) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagWatchRoot)
        let sinceID = since.map { FSEventStreamEventId($0) } ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, paths as CFArray, sinceID, latency, flags) else {
            return false
        }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            return false
        }
        stream = s
        return true
    }

    public func stop() {
        guard let s = stream else { return }
        stream = nil
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }
}
