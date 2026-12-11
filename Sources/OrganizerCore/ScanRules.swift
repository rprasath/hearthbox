import Foundation

/// Which folders are scanned, as include and exclude rules (the folder tree's ticks).
/// Ticking a folder includes everything under it, including subfolders made later; unticking a
/// folder inside a ticked one adds an exclude rule. The nearest rule above a folder decides.
public struct ScanRules: Equatable, Sendable {
    public enum State: Equatable, Sendable { case on, off, mixed }

    public var includes: Set<String>
    public var excludes: Set<String>
    /// Folders that rules above them do not reach (iCloud Drive lives inside ~/Library, which a
    /// ticked home folder does not scan).
    public var boundaries: Set<String>

    public init(includes: Set<String> = [], excludes: Set<String> = [], boundaries: Set<String> = []) {
        self.includes = includes; self.excludes = excludes; self.boundaries = boundaries
    }

    /// True when `rule` (at or above `path`) reaches it: no boundary in between.
    func reaches(_ rule: String, _ path: String) -> Bool {
        !boundaries.contains { b in b != rule && Self.isUnder(path, b) && Self.isUnder(b, rule) }
    }

    static func isUnder(_ p: String, _ folder: String) -> Bool { p == folder || p.hasPrefix(folder == "/" ? "/" : folder + "/") }

    /// The nearest rule at or above `path`: true for include, false for exclude, nil for none.
    public func rule(for path: String) -> Bool? {
        var best: (len: Int, include: Bool)?
        for i in includes where Self.isUnder(path, i) && i.count > (best?.len ?? -1) && reaches(i, path) { best = (i.count, true) }
        for e in excludes where Self.isUnder(path, e) && e.count >= (best?.len ?? -1) && reaches(e, path) { best = (e.count, false) }
        return best?.include
    }

    /// True when `path` is scanned. `autoExcluded` (a code project, app library, VM, backup
    /// folder) is only scanned when you ticked it yourself.
    public func isIncluded(_ path: String, autoExcluded: Bool = false) -> Bool {
        if autoExcluded { return includes.contains(path) }
        return rule(for: path) ?? false
    }

    /// Tick state for a row: a dash when some of what is under it differs.
    public func state(_ path: String, autoExcluded: Bool = false) -> State {
        let on = isIncluded(path, autoExcluded: autoExcluded)
        let below = (on ? excludes : includes).contains { $0 != path && Self.isUnder($0, path) }
        return below ? .mixed : (on ? .on : .off)
    }

    /// Tick or untick a folder: rules under it are cleared (a parent's tick covers everything),
    /// then one rule is added if the folder's state still differs from what the folders above give.
    public mutating func set(_ path: String, on: Bool, autoExcluded: Bool = false) {
        includes = includes.filter { !Self.isUnder($0, path) }
        excludes = excludes.filter { !Self.isUnder($0, path) }
        let inherited = autoExcluded ? false : (rule(for: path) ?? false)
        if on && !inherited { includes.insert(path) }
        if !on && inherited { excludes.insert(path) }
        // Exclude rules with no ticked folder above them mean nothing.
        excludes = excludes.filter { e in includes.contains { Self.isUnder(e, $0) && $0 != e } }
    }

    /// The folders to scan from: included folders not inside another included folder are roots;
    /// nested ones (a code project ticked inside Documents) are roots too, so they are scanned on their own.
    public var roots: [String] { includes.sorted() }

    /// Exclude rules under `root` (to skip while scanning it).
    public func excluded(under root: String) -> Set<String> {
        Set(excludes.filter { $0 != root && Self.isUnder($0, root) })
    }
}

extension LibraryConfig {
    /// The ticks as rules: each scanned folder is an include rule (the existing folder list, so
    /// nothing scanned changes on upgrade), unticked folders are exclude rules.
    public var scanRules: ScanRules {
        get {
            ScanRules(includes: Set(folders.filter { $0.role != .backup }.map(\.path)), excludes: Set(scanExcludedFolders),
                      boundaries: [FolderTree.iCloudDrivePath, FolderTree.homePath + "/Library"])
        }
        set {
            let added = newValue.includes.subtracting(folders.map(\.path))
            folders.removeAll { $0.role != .backup && !newValue.includes.contains($0.path) }
            for p in added.sorted() { folders.append(SourceFolder(path: p, role: .everything)) }
            scanExcludedFolders = newValue.excludes.sorted()
        }
    }
}

/// One folder in the folder picker.
public struct FolderNode: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public var symbol: String = "folder"
    /// Why it is left out unless you tick it: "Code project (.NET)", "Photos library", "Time Machine"…
    public var autoReason: String?
    /// macOS asks before an app reads it (Desktop, Documents, Downloads, iCloud Drive, drives).
    public var asksPermission = false
    public var isRoot = false

    public init(path: String, name: String, symbol: String = "folder", autoReason: String? = nil, asksPermission: Bool = false, isRoot: Bool = false) {
        self.path = path; self.name = name; self.symbol = symbol; self.autoReason = autoReason
        self.asksPermission = asksPermission; self.isRoot = isRoot
    }
}

/// Size and counts for a folder from names and sizes only (no file is opened).
public struct FolderSummary: Equatable, Sendable, Codable {
    public var bytes: Int64 = 0
    public var photos = 0
    public var videos = 0
    public var documents = 0
    /// Files only in iCloud (counted by their full size, not downloaded).
    public var inCloud = 0
    /// False while the walk is still going (numbers grow), or when it stopped at the item limit.
    public var complete = false
    public init() {}
}

public enum FolderTree {
    public static var homePath: String {
        (ProcessInfo.processInfo.environment["HEARTHBOX_TREE_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser).standardizedFileURL.path
    }
    public static var iCloudDrivePath: String { homePath + "/Library/Mobile Documents/com~apple~CloudDocs" }
    static let asksPermissionNames: Set<String> = ["Desktop", "Documents", "Downloads"]

    /// This Mac's home, iCloud Drive and each drive.
    public static func roots(volumes: [String], reasons: [String: String] = [:]) -> [FolderNode] {
        var out = [FolderNode(path: homePath, name: "This Mac (\((homePath as NSString).lastPathComponent))", symbol: "house", isRoot: true)]
        if FileManager.default.fileExists(atPath: iCloudDrivePath) {
            out.append(FolderNode(path: iCloudDrivePath, name: "iCloud Drive", symbol: "icloud", asksPermission: true, isRoot: true))
        }
        for v in volumes {
            out.append(FolderNode(path: v, name: (v as NSString).lastPathComponent, symbol: "externaldrive",
                                  autoReason: reasons[v] ?? timeMachineReason(v), asksPermission: true, isRoot: true))
        }
        return out
    }

    static func timeMachineReason(_ path: String) -> String? {
        let fm = FileManager.default
        if fm.fileExists(atPath: path + "/Backups.backupdb") || fm.fileExists(atPath: path + "/.timemachine")
            || (path as NSString).lastPathComponent.hasSuffix(".backupbundle") { return "Time Machine" }
        return nil
    }

    /// Subfolders of `path`, with the reason each is left out (if it is).
    /// `reasons`: more folders to leave out, such as Hearthbox's backup folders.
    public static func children(of path: String, reasons: [String: String] = [:]) -> [FolderNode] {
        let url = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var out: [FolderNode] = []
        for u in items {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isDirectory == true, v.isHidden != true else { continue }
            let p = u.standardizedFileURL.path
            let name = u.lastPathComponent
            if DocumentPackages.isDocument(u) { continue }
            var reason = reasons[p]
            if reason == nil, let unit = ScanUnits.detect(p) {
                switch unit.0 {
                case .code: reason = "Code project (\(unit.1))"
                case .appLibrary: reason = "\(unit.1) library"
                case .virtualMachine: reason = "Virtual machine (\(unit.1))"
                }
            }
            if reason == nil, v.isPackage == true { continue }
            if reason == nil, Scanner.skippedFolderNames.contains(name) { reason = name == "Backups.backupdb" ? "Time Machine" : "App or system data" }
            if reason == nil, path == homePath, Scanner.skippedTopLevelNames.contains(name) { reason = "App data and settings" }
            if reason == nil { reason = timeMachineReason(p) }
            out.append(FolderNode(path: p, name: name, symbol: symbol(for: name, parent: path), autoReason: reason,
                                  asksPermission: path == homePath && asksPermissionNames.contains(name)))
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func symbol(for name: String, parent: String) -> String {
        guard parent == homePath else { return "folder" }
        switch name {
        case "Desktop": return "menubar.dock.rectangle"
        case "Documents": return "doc"
        case "Downloads": return "arrow.down.circle"
        case "Pictures": return "photo"
        case "Movies": return "film"
        case "Music": return "music.note"
        default: return "folder"
        }
    }

    /// The suggested ticks for a new library: Pictures, Documents, Desktop and iCloud Drive.
    public static func defaultRules() -> ScanRules {
        var r = ScanRules()
        for n in ["Pictures", "Documents", "Desktop"] where FileManager.default.fileExists(atPath: homePath + "/" + n) {
            r.includes.insert(homePath + "/" + n)
        }
        if FileManager.default.fileExists(atPath: iCloudDrivePath) { r.includes.insert(iCloudDrivePath) }
        return r
    }

    /// Walks a folder reading only names and sizes. Code projects, app libraries, hidden and
    /// skipped folders are not counted (they would not be scanned). Calls `update` as it goes.
    public static func survey(_ path: String, limit: Int = 300_000, isCancelled: @Sendable () -> Bool = { false },
                              update: ((FolderSummary) -> Void)? = nil) -> FolderSummary {
        var s = FolderSummary()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                     errorHandler: { _, _ in true }) else { return s }
        var n = 0
        for case let u as URL in e {
            n += 1
            if n % 2000 == 0 {
                if isCancelled() { return s }
                update?(s)
            }
            if n > limit { return s }
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isDirectory == true, !DocumentPackages.isDocument(u) {
                let name = u.lastPathComponent
                let p = u.path
                let parent = (p as NSString).deletingLastPathComponent
                if v.isPackage == true || Scanner.skippedFolderNames.contains(name)
                    || (parent == homePath && Scanner.skippedTopLevelNames.contains(name)) || ScanUnits.detect(p) != nil {
                    e.skipDescendants()
                }
                continue
            }
            let size = Int64(v.fileSize ?? 0)
            s.bytes += size
            switch FileKind(fileExtension: u.pathExtension) {
            case .photo: if size >= Scanner.iconSizeLimit { s.photos += 1 }
            case .video: s.videos += 1
            case .document: s.documents += 1
            default: break
            }
            if CloudFiles.isEvicted(path: u.path) { s.inCloud += 1 }
        }
        s.complete = true
        update?(s)
        return s
    }
}
