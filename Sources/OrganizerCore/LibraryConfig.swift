import Foundation

public enum FolderRole: String, Codable, CaseIterable, Sendable {
    case photos, documents, backup
    /// A big folder such as the home folder or a whole drive: searched for both photos and documents.
    case everything

    public var label: String {
        switch self {
        case .photos: return "Photos"
        case .documents: return "Documents"
        case .backup: return "Backup copy"
        case .everything: return "Photos & documents"
        }
    }

    public var holdsPhotos: Bool { self == .photos || self == .everything }
    public var holdsDocuments: Bool { self == .documents || self == .everything }
}

public struct SourceFolder: Codable, Hashable, Identifiable, Sendable {
    public var id: String { path }
    public var path: String
    public var role: FolderRole
    /// Security-scoped bookmark so the app keeps access after relaunch (needed in the App Store sandbox).
    public var bookmark: Data?

    public init(path: String, role: FolderRole, bookmark: Data? = nil) {
        self.path = path
        self.role = role
        self.bookmark = bookmark
    }

    public var name: String { (path as NSString).lastPathComponent }
    public var isExternal: Bool { path.hasPrefix("/Volumes/") }
}

public enum OrganizeMode: String, Codable, Sendable {
    /// Files stay in the chosen folders; tidy subfolders are created inside each one.
    case inPlace
    /// Everything is gathered into one library folder.
    case libraryFolder
}

/// Everything the user chose in setup and settings. Saved as JSON.
public struct LibraryConfig: Codable, Sendable, Equatable {
    public var folders: [SourceFolder] = []
    public var organizeMode: OrganizeMode = .libraryFolder
    /// Used when organizeMode is .libraryFolder. Since 1.1 the library has three bases (below);
    /// this is the folder they started in (and where Review sits), when there is one.
    public var libraryPath: String?
    /// Where the library keeps documents, photos and videos: three folders, each on any drive.
    /// Nil: the folder of that name inside `libraryPath`.
    public var documentsBase: String?
    public var photosBase: String?
    public var videosBase: String?
    public var photoLayout: PhotoLayout = .byYear
    public var eventGapHours: Double = 8
    public var topics: [String] = Topics.defaults
    public var autoBackupWhenDriveConnected = true
    /// Background work: what comes first, which jobs run, and one or two lanes.
    public var backgroundPriority: WorkPriority = .balanced
    public var backgroundSpeed: WorkSpeed = .gentle
    public var backgroundOff: Set<BackgroundToggle> = []
    /// Folders unticked inside ticked ones (not scanned).
    public var scanExcludedFolders: [String] = []
    /// "I write software": back up code projects (without build output). They are never organized.
    public var backupCodeProjects = false
    /// Backup pool rules (copies per kind, fill limits, checks).
    public var pool = PoolSettings()
    /// Home Mac or companion (two Macs, one library).
    public var homeMac = HomeMacSettings()
    public var relief = ReliefSettings()
    /// Back up every file in the chosen folders, not only photos, videos and documents. Off by default.
    public var backupAllFiles = false
    /// Earlier copies of changed files are always kept on the drive (Versions); when on, they are thinned by `versionPolicy`.
    public var pruneVersions = true
    public var versionPolicy = VersionPolicy()
    /// More backup destinations (another drive, or a folder synced by iCloud Drive or Google Drive).
    public var extraBackupFolders: [String] = []
    public var eventNames: [String: String] = [:]
    /// Set when the user finishes the first-run screen.
    public var setupComplete = false
    /// The guided setup (plan v2): the step the user is on (1 Choose … 7 Make searchable), and
    /// whether it is finished. Until then only listing and fingerprints run in the background.
    public var guideStep = 1
    public var guideFinished = false
    /// Backup 1 and Backup 2 (1.4.0). The older backup drive, second place and pool were moved
    /// into these once (`backupsMigrated`); the pool no longer runs after that.
    public var backup1: BackupTarget?
    public var backup2: BackupTarget?
    public var backupsMigrated = false
    public var backupTargets: [BackupTarget] { [backup1, backup2].compactMap { $0 } }
    /// The user paused background fingerprinting and AI reading.
    public var backgroundPaused = false
    /// Rename camera-named photos (IMG_1234.HEIC) to their capture date when organizing. Off by default.
    public var renamePhotosByDate = false
    /// Folder levels for approved documents: topic, person/topic or topic/person.
    public var documentLayout: DocumentLayout = .topic
    /// Approved documents also get their topic and person as Finder tags.
    public var tagDocumentsInFinder = true
    /// Look up place names for photo locations. Off until the user turns it on: Apple's geocoder
    /// answers from its servers, so coordinates (about one per town) leave the Mac.
    public var lookUpPlaceNames = false
    /// Folders whose contents are never read for search (names and dates stay searchable).
    public var searchExcludedFolders: [String] = []
    /// Searchable items also appear in Spotlight.
    public var spotlightEnabled = true
    /// Files parked in Review for over 30 days go to the Trash at launch. Off unless the user turns it on.
    public var autoTrashReview = false
    /// Look for a new version on GitHub once a day.
    public var checkForUpdates = true
    /// Share of older backup copies re-checked on each backup run (1/30: every copy about once a month).
    public var backupVerifyFraction: Double = 1.0 / 30
    /// Put tax, medical and ID documents (and any with an ID number) in Spotlight too. Off by default.
    public var spotlightIncludesSensitive = false
    /// Watch the chosen folders while the app runs, so changes reach the library without ⌘R.
    public var watchFolders = true
    /// Folders whose new files the Automations rules look at (Downloads and Desktop to begin with).
    public var inboxFolders: [String] = LibraryConfig.defaultInboxFolders
    /// Automations rules, in order: the first that matches a file wins.
    public var inboxRules: [InboxRule] = InboxRule.defaults
    /// Show the Apple Photos library (read-only) next to your folders. Off until the user turns it on.
    public var includeApplePhotos = false
    /// Notifications, each can be turned off.
    public var notifyBackup = true
    public var notifyAutomation = true
    public var notifyBackupOverdue = true
    /// Notices 30 and 7 days before an important date (expiry, renewal, due) found in a document.
    public var notifyImportantDates = true
    /// Hearthbox's menu in the menu bar.
    public var showMenuBarExtra = true
    /// Closing the window keeps Hearthbox in the menu bar, still watching folders.
    public var keepRunningInMenuBar = false

    public init() {}

    /// ~/Downloads and ~/Desktop.
    public static var defaultInboxFolders: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        return ["Downloads", "Desktop"].map { (home as NSString).appendingPathComponent($0) }
    }

    /// ~/Hearthbox Inbox, which the user can create from Automations.
    public static var hearthboxInbox: String {
        (FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path as NSString).appendingPathComponent("Hearthbox Inbox")
    }

    private enum CodingKeys: String, CodingKey {
        case folders, organizeMode, libraryPath, documentsBase, photosBase, videosBase, photoLayout, eventGapHours, topics,
             autoBackupWhenDriveConnected, eventNames, setupComplete, backgroundPaused, renamePhotosByDate,
             documentLayout, tagDocumentsInFinder, lookUpPlaceNames, searchExcludedFolders, spotlightEnabled,
             autoTrashReview, checkForUpdates, backupVerifyFraction, spotlightIncludesSensitive,
             watchFolders, inboxFolders, inboxRules, includeApplePhotos, notifyBackup, notifyAutomation,
             notifyBackupOverdue, notifyImportantDates, showMenuBarExtra, keepRunningInMenuBar, guideStep, guideFinished, backup1, backup2, backupsMigrated,
             backupAllFiles, pruneVersions, versionPolicy, extraBackupFolders, backgroundPriority, backgroundSpeed, backgroundOff, scanExcludedFolders, backupCodeProjects, pool, homeMac, relief
    }

    /// Reads settings saved by any earlier version: missing keys keep their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LibraryConfig()
        folders = try c.decodeIfPresent([SourceFolder].self, forKey: .folders) ?? d.folders
        organizeMode = try c.decodeIfPresent(OrganizeMode.self, forKey: .organizeMode) ?? d.organizeMode
        libraryPath = try c.decodeIfPresent(String.self, forKey: .libraryPath)
        documentsBase = try c.decodeIfPresent(String.self, forKey: .documentsBase)
        photosBase = try c.decodeIfPresent(String.self, forKey: .photosBase)
        videosBase = try c.decodeIfPresent(String.self, forKey: .videosBase)
        // Settings from before 1.1 had one library folder: its Documents and Photos folders become
        // the bases, and videos stay in Photos where they were filed, so nothing moves.
        if let l = libraryPath, documentsBase == nil, photosBase == nil, videosBase == nil {
            documentsBase = (l as NSString).appendingPathComponent("Documents")
            photosBase = (l as NSString).appendingPathComponent("Photos")
            videosBase = photosBase
        }
        photoLayout = try c.decodeIfPresent(PhotoLayout.self, forKey: .photoLayout) ?? d.photoLayout
        eventGapHours = try c.decodeIfPresent(Double.self, forKey: .eventGapHours) ?? d.eventGapHours
        topics = try c.decodeIfPresent([String].self, forKey: .topics) ?? d.topics
        autoBackupWhenDriveConnected = try c.decodeIfPresent(Bool.self, forKey: .autoBackupWhenDriveConnected) ?? d.autoBackupWhenDriveConnected
        eventNames = try c.decodeIfPresent([String: String].self, forKey: .eventNames) ?? d.eventNames
        setupComplete = try c.decodeIfPresent(Bool.self, forKey: .setupComplete) ?? d.setupComplete
        guideStep = min(7, max(1, try c.decodeIfPresent(Int.self, forKey: .guideStep) ?? d.guideStep))
        guideFinished = try c.decodeIfPresent(Bool.self, forKey: .guideFinished) ?? d.guideFinished
        backup1 = try? c.decodeIfPresent(BackupTarget.self, forKey: .backup1)
        backup2 = try? c.decodeIfPresent(BackupTarget.self, forKey: .backup2)
        backupsMigrated = try c.decodeIfPresent(Bool.self, forKey: .backupsMigrated) ?? d.backupsMigrated
        backgroundPaused = try c.decodeIfPresent(Bool.self, forKey: .backgroundPaused) ?? d.backgroundPaused
        renamePhotosByDate = try c.decodeIfPresent(Bool.self, forKey: .renamePhotosByDate) ?? d.renamePhotosByDate
        documentLayout = try c.decodeIfPresent(DocumentLayout.self, forKey: .documentLayout) ?? d.documentLayout
        tagDocumentsInFinder = try c.decodeIfPresent(Bool.self, forKey: .tagDocumentsInFinder) ?? d.tagDocumentsInFinder
        lookUpPlaceNames = try c.decodeIfPresent(Bool.self, forKey: .lookUpPlaceNames) ?? d.lookUpPlaceNames
        searchExcludedFolders = try c.decodeIfPresent([String].self, forKey: .searchExcludedFolders) ?? d.searchExcludedFolders
        spotlightEnabled = try c.decodeIfPresent(Bool.self, forKey: .spotlightEnabled) ?? d.spotlightEnabled
        autoTrashReview = try c.decodeIfPresent(Bool.self, forKey: .autoTrashReview) ?? d.autoTrashReview
        checkForUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkForUpdates) ?? d.checkForUpdates
        backupVerifyFraction = try c.decodeIfPresent(Double.self, forKey: .backupVerifyFraction) ?? d.backupVerifyFraction
        spotlightIncludesSensitive = try c.decodeIfPresent(Bool.self, forKey: .spotlightIncludesSensitive) ?? d.spotlightIncludesSensitive
        watchFolders = try c.decodeIfPresent(Bool.self, forKey: .watchFolders) ?? d.watchFolders
        inboxFolders = try c.decodeIfPresent([String].self, forKey: .inboxFolders) ?? d.inboxFolders
        inboxRules = try c.decodeIfPresent([InboxRule].self, forKey: .inboxRules) ?? d.inboxRules
        includeApplePhotos = try c.decodeIfPresent(Bool.self, forKey: .includeApplePhotos) ?? d.includeApplePhotos
        notifyBackup = try c.decodeIfPresent(Bool.self, forKey: .notifyBackup) ?? d.notifyBackup
        notifyAutomation = try c.decodeIfPresent(Bool.self, forKey: .notifyAutomation) ?? d.notifyAutomation
        notifyBackupOverdue = try c.decodeIfPresent(Bool.self, forKey: .notifyBackupOverdue) ?? d.notifyBackupOverdue
        notifyImportantDates = try c.decodeIfPresent(Bool.self, forKey: .notifyImportantDates) ?? d.notifyImportantDates
        backupAllFiles = try c.decodeIfPresent(Bool.self, forKey: .backupAllFiles) ?? d.backupAllFiles
        backgroundPriority = (try? c.decodeIfPresent(WorkPriority.self, forKey: .backgroundPriority)) ?? d.backgroundPriority
        backgroundSpeed = (try? c.decodeIfPresent(WorkSpeed.self, forKey: .backgroundSpeed)) ?? d.backgroundSpeed
        scanExcludedFolders = try c.decodeIfPresent([String].self, forKey: .scanExcludedFolders) ?? d.scanExcludedFolders
        backupCodeProjects = try c.decodeIfPresent(Bool.self, forKey: .backupCodeProjects) ?? d.backupCodeProjects
        pool = (try? c.decodeIfPresent(PoolSettings.self, forKey: .pool)) ?? d.pool
        homeMac = (try? c.decodeIfPresent(HomeMacSettings.self, forKey: .homeMac)) ?? d.homeMac
        relief = (try? c.decodeIfPresent(ReliefSettings.self, forKey: .relief)) ?? d.relief
        backgroundOff = (try? c.decodeIfPresent(Set<BackgroundToggle>.self, forKey: .backgroundOff)) ?? d.backgroundOff
        pruneVersions = try c.decodeIfPresent(Bool.self, forKey: .pruneVersions) ?? d.pruneVersions
        versionPolicy = try c.decodeIfPresent(VersionPolicy.self, forKey: .versionPolicy) ?? d.versionPolicy
        extraBackupFolders = try c.decodeIfPresent([String].self, forKey: .extraBackupFolders) ?? d.extraBackupFolders
        showMenuBarExtra = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarExtra) ?? d.showMenuBarExtra
        keepRunningInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .keepRunningInMenuBar) ?? d.keepRunningInMenuBar
    }

    public var photoRoots: [String] { folders.filter { $0.role.holdsPhotos }.map(\.path) }
    public var documentRoots: [String] { folders.filter { $0.role.holdsDocuments }.map(\.path) }
    /// The background-work rules from these settings.
    /// Folders you ticked yourself: never left out as a code project, app library or VM.
    public var explicitScanPaths: Set<String> { Set(folders.map(\.path)) }

    public var backgroundScheduler: BackgroundScheduler {
        var s = BackgroundScheduler(priority: backgroundPriority, speed: backgroundSpeed, off: backgroundOff, lookUpPlaces: lookUpPlaceNames)
        s.setupStage = !guideFinished && guideStep < 7
        s.poolOff = backupsMigrated
        return s
    }

    public var sourceRoots: [String] {
        let chosen = folders.filter { $0.role != .backup }.map(\.path)
        return chosen + libraryRoots.filter { !chosen.contains($0) }
    }

    /// The library's bases, each once (a base inside the library folder or another base is not repeated).
    public var libraryBases: [String] {
        var out: [String] = []
        for b in [documentLibraryRoot, photoLibraryRoot, videoLibraryRoot].compactMap({ $0 }) where organizeMode == .libraryFolder && !out.contains(b) {
            out.append(b)
        }
        return out
    }

    /// Folders scanned as the library: the library folder and any base outside it.
    public var libraryRoots: [String] {
        let all = (libraryPath.map { [$0] } ?? []) + libraryBases
        var out: [String] = []
        for r in all where !out.contains(r) && !all.contains(where: { $0 != r && r.hasPrefix($0 + "/") }) { out.append(r) }
        return out
    }

    public var hasLibrary: Bool { !libraryRoots.isEmpty }

    /// Whether a path is inside one of the library's bases (or the library folder).
    public func isInLibrary(_ path: String) -> Bool { libraryRoots.contains { path == $0 || path.hasPrefix($0 + "/") } }
    public var backupFolder: SourceFolder? { folders.first { $0.role == .backup } }
    /// Every backup destination: the drive, then any extra ones.
    public var backupPaths: [String] { (backupFolder.map { [$0.path] } ?? []) + extraBackupFolders }
    public var isSetUp: Bool { setupComplete && !folders.isEmpty }

    /// Where organized photos go.
    public var photoLibraryRoot: String? {
        switch organizeMode {
        case .libraryFolder: return photosBase ?? libraryPath.map { ($0 as NSString).appendingPathComponent("Photos") }
        case .inPlace: return inPlaceRoot(role: .photos, subfolder: "Organized Photos")
        }
    }

    /// In place, files are tidied inside the first Photos (or Documents) folder. A whole-Mac
    /// folder such as the home folder gets a dedicated subfolder instead of being rearranged.
    private func inPlaceRoot(role: FolderRole, subfolder: String) -> String? {
        if let f = folders.first(where: { $0.role == role }) { return f.path }
        return folders.first { $0.role == .everything }.map { ($0.path as NSString).appendingPathComponent(subfolder) }
    }

    /// Where organized documents go.
    public var documentLibraryRoot: String? {
        switch organizeMode {
        case .libraryFolder: return documentsBase ?? libraryPath.map { ($0 as NSString).appendingPathComponent("Documents") }
        case .inPlace: return inPlaceRoot(role: .documents, subfolder: "Organized Documents")
        }
    }

    /// Where organized videos go: the Videos base, else with the photos. A Live Photo's movie always
    /// stays with its photo.
    public var videoLibraryRoot: String? {
        switch organizeMode {
        case .libraryFolder: return videosBase ?? photoLibraryRoot
        case .inPlace: return photoLibraryRoot
        }
    }

    /// The library base for a kind of file.
    public func libraryRoot(for kind: FileKind) -> String? {
        switch kind {
        case .photo: return photoLibraryRoot
        case .video: return videoLibraryRoot
        default: return documentLibraryRoot
        }
    }

    /// The folder the Review folders sit in: the library folder, else the first photos (or whole-Mac)
    /// folder, else the first documents folder.
    var reviewBase: String? { libraryPath ?? photosBase ?? documentsBase ?? photoRoots.first ?? documentRoots.first }

    /// Where newly parked files go.
    public var reviewRoot: String? {
        reviewBase.map { ($0 as NSString).appendingPathComponent(ReviewFolder.name) }
    }

    /// Every Review folder: today's and the one older versions used ("Review (duplicates)").
    public var reviewRoots: [String] {
        guard let base = reviewBase else { return [] }
        return [ReviewFolder.name, ReviewFolder.legacyName].map { (base as NSString).appendingPathComponent($0) }
    }

    /// "<review>/" prefixes (also with symlinks resolved), for leaving parked files out of lists.
    public var reviewPrefixes: [String] {
        Array(Set(reviewRoots.flatMap { r in
            [r, (r as NSString).standardizingPath, (r as NSString).resolvingSymlinksInPath]
        }).map { $0 + "/" })
    }

    /// Folders a scan of `root` must not enter: other chosen folders nested inside it (they are
    /// scanned as their own root), the backup copy and the duplicates Review folder.
    public func excludedPaths(whenScanning root: String) -> Set<String> {
        var out = Set<String>()
        for other in sourceRoots where other != root && other.hasPrefix(root + "/") { out.insert(other) }
        for b in backupPaths { out.insert(b) }
        // Backup 1 and 2 are never scanned, wherever their folders are.
        for t in backupTargets { out.formUnion(t.folders) }
        for r in reviewRoots { out.insert(r) }
        out.formUnion(scanRules.excluded(under: root))
        return out
    }

    /// Where the index and settings live: `~/Library/Application Support/Organizer`, or the folder
    /// in the `ORGANIZER_DATA_DIR` environment variable (for trying the app without touching real data).
    /// The data folder: `HEARTHBOX_DATA_DIR` (or the older `ORGANIZER_DATA_DIR`) when set, else
    /// ~/Library/Application Support/Hearthbox. The app used to be called Organizer: its old data
    /// folder is moved over (not copied) the first time, so the index, settings, thumbnails and
    /// background progress carry on.
    public static var supportDirectory: URL {
        let env = ProcessInfo.processInfo.environment
        let dir: URL
        if let custom = env["HEARTHBOX_DATA_DIR"] ?? env["ORGANIZER_DATA_DIR"], !custom.isEmpty {
            dir = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            dir = DataFolder.prepare(in: base)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Only this user account may read the index, thumbnails and settings.
        DataProtection.restrictFolder(dir.path)
        return dir
    }

    public static func load(from url: URL = supportDirectory.appendingPathComponent("config.json")) -> LibraryConfig {
        DataProtection.restrictFile(url.path)  // settings saved by older versions were 0644
        guard let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(LibraryConfig.self, from: data) else { return LibraryConfig() }
        return c
    }

    public func save(to url: URL = supportDirectory.appendingPathComponent("config.json")) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: url, options: .atomic)
        DataProtection.restrictFile(url.path)
    }
}

/// File permissions for Hearthbox's own data: the folder is 0700 and the index and settings 0600,
/// so other user accounts on the Mac cannot read them.
public enum DataProtection {
    public static func restrictFolder(_ path: String) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }

    public static func restrictFile(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}

/// The app's data folder inside Application Support, and the one-time move from the old name.
public enum DataFolder {
    public static let name = "Hearthbox"
    public static let legacyName = "Organizer"

    /// Returns `<base>/Hearthbox`. If it does not exist yet and `<base>/Organizer` does, the old
    /// folder is renamed to the new one first (a move on the same disk: nothing is copied or lost).
    @discardableResult
    public static func prepare(in base: URL, fileManager fm: FileManager = .default) -> URL {
        let new = base.appendingPathComponent(name, isDirectory: true)
        let old = base.appendingPathComponent(legacyName, isDirectory: true)
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: new.path), fm.fileExists(atPath: old.path, isDirectory: &isDir), isDir.boolValue {
            try? fm.moveItem(at: old, to: new)
        }
        return new
    }
}
