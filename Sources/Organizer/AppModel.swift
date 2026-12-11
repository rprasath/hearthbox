import AVFoundation
import AppKit
import Foundation
import OrganizerCore
import SwiftUI

/// The sidebar's places (see SidebarItem in OrganizerCore).
typealias Screen = SidebarItem

/// A set of changes waiting for the user to confirm in the plan preview.
struct PendingPlan: Identifiable {
    let id = UUID()
    let title: String
    let summary: PlanSummary
    let moves: [PlannedMove]
    let label: String
    let newRoots: [String]
    /// Where the files go and what that takes (drive space, iCloud upload).
    var sizes: LibraryBases.Preview?
    let then: (() -> Void)?
}

/// Progress of the background queue (phase 2 of scanning): fingerprints, then AI reading.
struct QueueProgress: Equatable {
    enum Phase { case fingerprinting, thumbnails, reading, faces, scoring, places, searchIndex, photoContent, documentText }
    var totalFiles = 0
    var pendingFingerprints = 0
    var totalDocuments = 0
    /// Documents to read, plus documents to match to people again after a profile change.
    var pendingDocuments = 0
    var totalPhotos = 0
    /// Photos not yet looked at for faces (0 when this Mac has no face engine).
    var pendingFaces = 0
    /// Photos without a grid thumbnail on disk yet.
    var pendingThumbnails = 0
    /// Photos not yet checked for quality (similar shots, best photos).
    var pendingScores = 0
    /// Areas whose place name is not looked up yet.
    var pendingPlaces = 0
    /// Similar-shot stacks need building again (scores or the grouping rules changed).
    var stacksPending = false
    /// Files whose search entry is missing or out of date.
    var pendingSearch = 0
    /// Photos not yet looked at for things and text (search).
    var pendingPhotoContent = 0
    /// Documents whose full text is not read yet (search).
    var pendingDocumentText = 0
    /// Documents not yet looked at for important dates (expiry, renewal, due).
    var pendingDates = 0
    var running = false
    var phase: Phase?
    /// What each lane is doing now (one entry with one lane).
    var lanes: [BackgroundJob.Lane: BackgroundJob] = [:]
    var twoLanes = false
    /// Switches that are off: their pending work is shown as off, not as stuck.
    var off: Set<BackgroundToggle> = []
    var lookUpPlaces = false
    var waitingForLowPower = false

    func on(_ t: BackgroundToggle) -> Bool { !off.contains(t) }

    /// Work left that is switched on (switched-off work is not waited for).
    /// Pool copies to make with a drive plugged in.
    var pendingPool = 0

    var hasWork: Bool {
        pendingPool > 0 || (on(.fingerprints) && pendingFingerprints > 0) || (on(.aiSorting) && pendingDocuments > 0) || (on(.faces) && pendingFaces > 0)
            || (on(.thumbnails) && pendingThumbnails > 0) || (on(.photoQuality) && (pendingScores > 0 || stacksPending))
            || (lookUpPlaces && pendingPlaces > 0) || pendingSearch > 0 || (on(.photoContent) && pendingPhotoContent > 0)
            || (on(.documentText) && pendingDocumentText > 0) || (on(.importantDates) && pendingDates > 0)
    }

    /// "Off: faces (1,200), thumbnails (300)": pending work whose switch is off.
    var offSummary: String? {
        let items: [(BackgroundToggle, Int)] = [(.fingerprints, pendingFingerprints), (.aiSorting, pendingDocuments), (.faces, pendingFaces),
                                                (.thumbnails, pendingThumbnails), (.photoQuality, pendingScores),
                                                (.photoContent, pendingPhotoContent), (.documentText, pendingDocumentText),
                                                (.importantDates, pendingDates)]
        let parts = items.filter { off.contains($0.0) && $0.1 > 0 }.map { "\($0.0.label.lowercased()) (\($0.1.formatted()))" }
        return parts.isEmpty ? nil : "Off: " + parts.joined(separator: ", ")
    }

    /// "Documents: Reading document text · Photos: Preparing thumbnails" while two lanes run.
    var laneLabel: String? {
        guard running, !lanes.isEmpty else { return nil }
        if twoLanes {
            return [BackgroundJob.Lane.documents, .photos].compactMap { l in
                lanes[l].map { "\(l == .documents ? "Documents" : "Photos"): \($0.label)" }
            }.joined(separator: " · ")
        }
        return lanes.values.first?.label
    }

    /// "Fingerprinting 1,203 of 48,000" / "AI reading documents 210 of 3,100".
    func label(paused: Bool) -> String? {
        guard hasWork else { return offSummary.map { paused ? "Paused · " + $0 : $0 } }
        if waitingForLowPower { return "Waiting: Low Power Mode is on" }
        let fp = "Fingerprinting \((totalFiles - pendingFingerprints).formatted()) of \(totalFiles.formatted())"
        let ai = "AI reading documents \((totalDocuments - pendingDocuments).formatted()) of \(totalDocuments.formatted())"
        let thumbs = "Preparing thumbnails \((totalPhotos - pendingThumbnails).formatted()) of \(totalPhotos.formatted())"
        let scoring = "Checking photo quality \((totalPhotos - pendingScores).formatted()) of \(totalPhotos.formatted())"
        let places = "Looking up places (\(pendingPlaces.formatted()) left)"
        let faces = "Finding faces \((totalPhotos - pendingFaces).formatted()) of \(totalPhotos.formatted())"
        let search = "Updating search (\(pendingSearch.formatted()) left)"
        let content = "Looking at photos for search \((totalPhotos - pendingPhotoContent).formatted()) of \(totalPhotos.formatted())"
        let docText = "Reading document text \((totalDocuments - pendingDocumentText).formatted()) of \(totalDocuments.formatted())"
        let text: String
        switch phase {
        case .reading: text = ai
        case .fingerprinting: text = fp
        case .faces: text = faces
        case .thumbnails: text = thumbs
        case .scoring: text = pendingScores > 0 ? scoring : "Grouping similar shots"
        case .places: text = places
        case .searchIndex: text = search
        case .photoContent: text = content
        case .documentText: text = docText
        case nil: text = pendingFingerprints > 0 ? fp : pendingThumbnails > 0 ? thumbs : pendingDocuments > 0 ? ai
            : pendingFaces > 0 ? faces : pendingScores > 0 ? scoring : pendingPlaces > 0 ? places
            : pendingDocumentText > 0 ? docText : pendingPhotoContent > 0 ? content : pendingSearch > 0 ? search
            : pendingDates > 0 ? "Finding important dates" : "Grouping similar shots"
        }
        // With one lane the detailed counts ("… 210 of 3,100") read better than the bare job name.
        var shown = twoLanes ? (laneLabel ?? text) : text
        if let o = offSummary { shown += " · " + o }
        return paused ? "Paused · " + shown : shown
    }

    var fraction: Double? {
        switch phase ?? (pendingFingerprints > 0 ? .fingerprinting : pendingThumbnails > 0 ? .thumbnails
                         : pendingDocuments > 0 ? .reading : .faces) {
        case .fingerprinting: return totalFiles == 0 ? nil : Double(totalFiles - pendingFingerprints) / Double(totalFiles)
        case .thumbnails: return totalPhotos == 0 ? nil : Double(totalPhotos - pendingThumbnails) / Double(totalPhotos)
        case .scoring: return totalPhotos == 0 ? nil : Double(totalPhotos - pendingScores) / Double(totalPhotos)
        case .places, .searchIndex: return nil
        case .photoContent: return totalPhotos == 0 ? nil : Double(max(0, totalPhotos - pendingPhotoContent)) / Double(totalPhotos)
        case .documentText: return totalDocuments == 0 ? nil : Double(max(0, totalDocuments - pendingDocumentText)) / Double(totalDocuments)
        case .reading: return totalDocuments == 0 ? nil : Double(max(0, totalDocuments - pendingDocuments)) / Double(totalDocuments)
        case .faces: return totalPhotos == 0 ? nil : Double(totalPhotos - pendingFaces) / Double(totalPhotos)
        }
    }
}

/// True at most once an hour.
final class HourlyGate: @unchecked Sendable {
    private var last = Date.distantPast
    private let lock = NSLock()
    func checkAndSet(now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard now.timeIntervalSince(last) > 3600 else { return false }
        last = now
        return true
    }
}

/// Lets background tasks reach the model without keeping it alive.
final class WeakModel: @unchecked Sendable {
    weak var model: AppModel?
    init(_ model: AppModel) { self.model = model }
}

/// App state shared by every screen. Heavy work runs off the main thread.
@MainActor
final class AppModel: ObservableObject {
    @Published var config: LibraryConfig
    /// The selected sidebar item, remembered across launches.
    @Published var screen: Screen = SidebarItem.restore(UserDefaults.standard.string(forKey: "sidebarSelection")) {
        didSet { if screen != oldValue { UserDefaults.standard.set(screen.rawValue, forKey: "sidebarSelection") } }
    }
    /// Bumped by ⌘F to put the cursor in the search field.
    @Published var searchFocusRequest = 0
    /// A file to open on the Search screen (a Spotlight result was opened).
    @Published var searchOpenRequest: String?

    @Published var photos: [IndexedFile] = []
    @Published var videos: [IndexedFile] = []
    @Published var favourites: Set<String> = []
    /// Quality scores (without feature prints), for covers, best-of and the utility filter.
    @Published var shotScores: [String: ShotAnalysis] = [:]
    /// Similar-shot stacks: id → paths (best first), and path → stack id.
    @Published var stacks: [String: [String]] = [:]
    @Published var stackOfPath: [String: String] = [:]
    @Published var stackChoices: [String: Bool] = [:]
    @Published var familyMarks = FamilyMarks()
    /// Area key → place name.
    @Published var placeNames: [String: String] = [:]
    @Published var albums: [FileIndex.Album] = []
    @Published var durations: [String: Double] = [:]
    /// The timeline video being made: progress 0…1, or nil.
    @Published var videoProgress: Double?
    var videoTask: Task<Void, Never>?
    @Published var documents: [IndexedFile] = []
    @Published var duplicateGroups: [DuplicateGroup] = []
    @Published var documentSuggestions: [DocumentSuggestion] = []
    @Published var backupStatus: BackupStatus?
    /// Status of each extra backup place, by path.
    @Published var extraBackupStatuses: [String: BackupStatus] = [:]
    /// Indexed files whose content is only in iCloud (never read; skipped by duplicates and backup).
    @Published var cloudOnlyCount = 0
    /// Files parked in the Review folders (Safety & Setup > Review).
    @Published var reviewItems: [ReviewItem] = []
    @Published var reviewLoaded = false
    /// Chosen folders (or Desktop/Documents/Downloads inside them) that macOS refused to let Hearthbox read.
    @Published var deniedFolders: [String] = []
    /// Files the Automations rules suggest filing (Suggest mode).
    @Published var inboxSuggestions: [InboxMatch] = []
    var inboxCheckTask: Task<Void, Never>?
    /// The Apple Photos library (read-only, opt-in): its assets and folder photos also in it.
    @Published var applePhotos: [ApplePhotoAsset] = []
    @Published var alreadyInPhotos: [AlreadyInPhotos] = []
    @Published var applePhotosAccess: ApplePhotosLibrary.Access = .notAsked
    var applePhotosTask: Task<Void, Never>?
    var applePhotosSyncDebounce: Task<Void, Never>?
    var applePhotosObserver: ApplePhotosObserver?
    var inboxTimer: Timer?
    var overdueTimer: Timer?
    /// Expiry, renewal and due dates from documents, from 30 days ago to 120 days ahead.
    @Published var upcomingDates: [ImportantDate] = []
    var lastDatesReload = Date.distantPast
    /// A drag that started in Hearthbox's own grid is under way (so the window doesn't offer "Sort these").
    @Published var internalDragActive = false

    /// Non-nil while something long is running; shown in the toolbar.
    @Published var activity: String?
    @Published var activityProgress: Double?
    @Published var lastMessage: String?
    /// The newest batch Undo Last Move (⌥⌘Z) puts back. Remembered across launches.
    @Published var lastUndoBatch: String? {
        didSet { UserDefaults.standard.set(lastUndoBatch, forKey: "lastUndoBatch") }
    }
    /// Its label, for the menu ("Undo “Organized 300 photos”").
    @Published var lastUndoLabel: String?
    /// Every batch of changes, for Safety & Setup > History.
    @Published var history: [FileMover.Batch] = []
    @Published var aiEngineName: String = "Keywords"
    @Published var queue = QueueProgress()
    @Published var pendingPlan: PendingPlan?

    // Family and people
    @Published var profiles: [FamilyProfile] = []
    @Published var faceGroups: [FaceGroup] = []
    /// Photo path -> names of the people in it.
    @Published var peopleByPhoto: [String: [String]] = [:]
    /// Apple's face grouping (macOS 27+); nil on older systems.
    let faceEngine: (any FaceGrouping)?

    // Clean-up and space
    @Published var cleanupCandidates: [CleanupCandidate] = []
    @Published var cleanupScanned = false

    let index: FileIndex
    /// Folder watching (AppModel+Watching).
    var watcher: FolderWatcher?
    var watchResumeID: UInt64?
    var pendingWatchActions: [WatchAction] = []
    var watchUpdateRunning = false
    var accessedURLs: [URL] = []
    private var mountObserver: NSObjectProtocol?
    var queueTask: Task<Void, Never>?
    /// Makes grid thumbnails ahead of time in the background queue.
    let thumbnailMaker: ThumbnailPregenerator

    /// Folders kept whole: code projects, app libraries, virtual machines.
    @Published var scanUnits: [ScanUnit] = []
    /// Drives Hearthbox knows, and how many copies each file has.
    @Published var drives: [DriveRecord] = []
    @Published var protection: ProtectionReport?
    @Published var poolMembers: [PoolMember] = []
    @Published var poolStatus: PoolStatus?
    var reloadGeneration = 0
    var countingQueueFlag = false
    var pendingQueueStart = false
    // Guided setup
    @Published var guideLater = false
    @Published var folderProgress: [String: FolderProgress] = [:]
    @Published var folderPairs: [FolderPairs.Pair] = []
    @Published var computingPairs = false
    var countingFolders = false
    var fingerprintSamples: [(Date, Int)] = []
    var scanSoonTask: Task<Void, Never>?
    var rescanAfterThis = false
    @Published var backupSpace: BackupSpace?
    @Published var backupTargetInfo: [Int: BackupTargetInfo] = [:]
    @Published var backupCopyCounts: [String: Int] = [:]
    @Published var backupCancel: CancelFlag?
    @Published var organizeSummary: OrganizeSummary?
    @Published var processOnceSkipped = 0
    @Published var weekly: WeeklySummary?
    /// Files on pool drives already counted as backup copies (One library shows it).
    @Published var adoptedCopyCount = 0
    /// Set while a scan runs: Stop sets it.
    @Published var scanCancel: CancelFlag?
    /// Drives plugged in now and the library folders' drives, read in the background (asking macOS
    /// about a sleeping disk can take seconds, so never while the screen draws).
    @Published var mountedDrives: [VolumeFacts] = []
    @Published var baseInfos: [String: BaseInfo] = [:]
    var syncedFoldersCache: [String] = []
    var driveFactsTask: Task<Void, Never>?
    /// Library files only in iCloud, brought down for backup: still waiting (and how many arrived).
    @Published var libraryCloudWaiting = 0
    /// One library: what is where, and the folders whose files are safe in the library and pool.
    @Published var oneLibraryMeasure: OneLibrary.Measure?
    @Published var safeToClear: [OneLibrary.ClearCandidate] = []
    @Published var measuring = false
    /// Other Macs working on the shared folders right now (their heartbeat is under 10 minutes old).
    @Published var otherMacs: [Heartbeat.Beat] = []
    var heartbeatTimer: Timer?
    /// iCloud relief: candidates per category, archived items, and what is running.
    @Published var reliefItems: [ReliefCategory: [ReliefItem]] = [:]
    @Published var reliefArchived: [String: ArchivedItem] = [:]
    @Published var reliefStatus: String?
    @Published var reliefAnalysisLeft = 0
    @Published var reliefRemovable = Set<String>()
    var reliefAssetsByID: [String: ReliefAsset] = [:]
    var reliefTask: Task<Void, Never>?
    /// Multiple Macs: the merged shared state, other Macs, requests, and pool drives of another Mac.
    @Published var sharedMerged: [String: SharedEntry] = [:]
    @Published var sharedProblem: String?
    @Published var foreignPoolDrives: [(volume: VolumeFacts, mac: String)] = []
    let sharedClock = HybridClock(mac: MacID.current())
    var driveObservers: [NSObjectProtocol] = []
    var lastPoolNotice = Date.distantPast

    init() {
        config = LibraryConfig.load()
        let dbURL = LibraryConfig.supportDirectory.appendingPathComponent("index.sqlite")
        do {
            index = try FileIndex(path: dbURL.path)
        } catch {
            // Fall back to memory so the app still opens; the user sees the error.
            index = try! FileIndex.inMemory()
            let dir = LibraryConfig.supportDirectory.path
            lastMessage = isDiskFullError(error) || DiskSpace.isLow(dir)
                ? DiskSpace.fullMessage(dir) + " Until then nothing found is saved."
                : "Could not open the library index: \(error.localizedDescription)"
        }
        // A crash between moving a file and recording it leaves a pending journal row: finish or drop it.
        _ = try? FileMover(index: index).reconcile()
        faceEngine = FaceEngines.system(dataDirectory: LibraryConfig.supportDirectory)
        thumbnailMaker = ThumbnailPregenerator(store: ThumbnailCache.shared.store, index: index)
        // No face grouping before macOS 27: a People selection saved on another Mac opens the library.
        if faceEngine == nil && screen == .people { screen = .library }
        resolveBookmarks()
        restoreLastUndo()
        migrateBackupsOnce()
        refreshProcessOnce()
        reloadFromIndex()
        reloadScanUnits()
        leaveOutCodeProjectsOnce()
        watchForBackupDrive()
        migrateBackupFoldersToPoolOnce()
        beat()
        reloadPool()
        watchDrivesForProtection()
        refreshProtection()
        // Resume fingerprinting and AI reading where the last session stopped.
        startBackgroundWork()
        refreshThumbnailCache()
        autoTrashOldReviewItems()
        checkForUpdatesIfDue()
        startWatching()
        startInboxTimer()
        if config.includeApplePhotos { syncApplePhotos() }
        startOverdueBackupCheck()
        reloadImportantDates()
    }

    /// Off the main thread: removes thumbnails of files that left the index, trims the cache to
    /// its size limit, counts photos still without a thumbnail, then lets the queue make them.
    func refreshThumbnailCache() {
        let index = self.index, store = ThumbnailCache.shared.store, maker = thumbnailMaker
        maker.reset()
        Task.detached(priority: .utility) {
            store.maintain(index: index)
            let left = maker.remaining()
            await MainActor.run {
                self.queue.pendingThumbnails = left.total - left.done
                self.startBackgroundWork()
            }
        }
    }

    // MARK: Folders

    func saveConfig() {
        do { try config.save() } catch { lastMessage = "Could not save settings: \(error.localizedDescription)" }
    }

    /// Shows the macOS folder picker and adds the chosen folder with a role.
    func pickFolder(role: FolderRole) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Choose"
        panel.message = role == .backup ? "Choose a folder on your external drive for the backup copy"
                                        : "Choose a folder with your \(role.label.lowercased())"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { addFolder(url, role: role) }
    }

    func addFolder(_ url: URL, role: FolderRole) {
        let path = url.standardizedFileURL.path
        guard !config.folders.contains(where: { $0.path == path }) else { return }
        let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        if url.startAccessingSecurityScopedResource() { accessedURLs.append(url) }
        if role == .backup { config.folders.removeAll { $0.role == .backup } }
        config.folders.append(SourceFolder(path: path, role: role, bookmark: bookmark))
        saveConfig()
        startWatching()
        if role == .backup { refreshBackupStatus(); backupDriveChosen() } else { scanSoon() }
    }

    /// "Scan my whole Mac": the home folder plus, one by one, each external drive. Each is
    /// confirmed in the system folder panel, which also grants access when sandboxed.
    func addWholeMac() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = home
        panel.prompt = "Scan This Folder"
        panel.message = "Hearthbox will look through your whole home folder for photos, videos and documents. It skips apps, Library, caches and system files, and never changes anything without asking."
        if panel.runModal() == .OK, let url = panel.url { addFolder(url, role: .everything) }

        for volume in Self.externalVolumes() where !config.folders.contains(where: { $0.path == volume.standardizedFileURL.path }) {
            let p = NSOpenPanel()
            p.canChooseDirectories = true
            p.canChooseFiles = false
            p.allowsMultipleSelection = false
            p.directoryURL = volume
            p.prompt = "Scan This Drive"
            p.message = "Also look for photos and documents on the drive \u{201C}\(volume.lastPathComponent)\u{201D}? Click Cancel to skip it."
            if p.runModal() == .OK, let url = p.url { addFolder(url, role: .everything) }
        }
    }

    /// Mounted drives under /Volumes, not the startup disk.
    nonisolated static func externalVolumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeIsRootFileSystemKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.filter { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return url.path.hasPrefix("/Volumes/") && v?.volumeIsRootFileSystem != true && v?.volumeIsBrowsable != false
        }
    }

    func removeFolder(_ folder: SourceFolder) {
        config.folders.removeAll { $0.path == folder.path }
        saveConfig()
        startWatching()
    }

    func pickLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use this folder"
        panel.message = "Choose where your organized library should live"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.startAccessingSecurityScopedResource() { accessedURLs.append(url) }
        setLibraryFolder(url.standardizedFileURL.path)
    }

    private func resolveBookmarks() {
        for f in config.folders {
            guard let data = f.bookmark else { continue }
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale),
               url.startAccessingSecurityScopedResource() {
                accessedURLs.append(url)
            }
        }
    }

    // MARK: Scanning

    /// Everything the screens show from the index, read in the background (with hundreds of
    /// thousands of files from drives this takes seconds) and then shown at once. A newer reload
    /// wins over an older one still running.
    func reloadFromIndex() {
        reloadGeneration += 1
        let gen = reloadGeneration
        let index = self.index, prefixes = config.reviewPrefixes, withFaces = faceEngine != nil
        Task.detached(priority: .userInitiated) {
            func outside(_ files: [IndexedFile]) -> [IndexedFile] {
                prefixes.isEmpty ? files : files.filter { f in !prefixes.contains { f.path.hasPrefix($0) } }
            }
            let photos = outside((try? index.files(kind: .photo)) ?? [])
            let videos = outside((try? index.files(kind: .video)) ?? [])
            let documents = outside((try? index.files(kind: .document)) ?? [])
            let extras = PhotoExtras.load(index)
            let profiles = (try? index.profiles()) ?? []
            let names = Dictionary(profiles.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            let faceGroups = withFaces ? ((try? FaceStore(index: index).groups()) ?? []) : []
            let peopleByPhoto = withFaces ? ((try? FaceStore(index: index).peopleByPhoto(names: names)) ?? [:]) : [:]
            let cloud = (try? index.cloudCount()) ?? 0
            await MainActor.run {
                guard gen == self.reloadGeneration else { return }
                self.photos = photos
                self.videos = videos
                self.documents = documents
                self.apply(extras)
                self.profiles = profiles
                if withFaces { self.faceGroups = faceGroups; self.peopleByPhoto = peopleByPhoto }
                self.cloudOnlyCount = cloud
                self.refreshQueueCounts()
                self.reloadDocumentSuggestions()
                self.refreshBackupStatus()
                self.reloadHistory()
                if self.config.includeApplePhotos && !self.applePhotos.isEmpty { self.recomputeAlreadyInPhotos() }
            }
        }
    }

    func reloadHistory() {
        history = (try? FileMover(index: index).history()) ?? []
        if let b = lastUndoBatch, let h = history.first(where: { $0.batch == b }), !h.isUndone {
            lastUndoLabel = h.label
        } else {
            lastUndoBatch = nil
            lastUndoLabel = nil
        }
    }

    /// The last undoable batch survives a relaunch, as long as something in it can still be put back.
    private func restoreLastUndo() {
        guard let saved = UserDefaults.standard.string(forKey: "lastUndoBatch") else { return }
        let open = (try? FileMover(index: index).recentBatches(limit: 50)) ?? []
        lastUndoBatch = open.contains { $0.batch == saved } ? saved : nil
    }

    /// Files parked in the Review folder stay in the index (so Undo can bring them back) but are
    /// not shown in the library or offered again.
    func outsideReview(_ files: [IndexedFile]) -> [IndexedFile] {
        let prefixes = config.reviewPrefixes
        guard !prefixes.isEmpty else { return files }
        return files.filter { f in !prefixes.contains { f.path.hasPrefix($0) } }
    }

    var personNames: [Int64: String] { Dictionary(profiles.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }) }

    /// Phase 1: a quick walk that lists files. Fingerprints and AI reading follow in the background.
    func scanAll() {
        let roots = config.sourceRoots.filter { FileManager.default.fileExists(atPath: $0) }
        guard !roots.isEmpty, activity == nil else { return }
        activity = "Scanning your folders…"
        let index = self.index
        let explicit = config.explicitScanPaths
        let excluded = Dictionary(uniqueKeysWithValues: roots.map { ($0, config.excludedPaths(whenScanning: $0)) })
        let cancel = CancelFlag()
        scanCancel = cancel
        Task.detached(priority: .userInitiated) {
            var total = ScanResult()
            for root in roots {
                if cancel.isSet { break }
                var scanner = Scanner(index: index, excludedPaths: excluded[root] ?? [], minPhotoBytes: Scanner.iconSizeLimit)
                scanner.explicitPaths = explicit
                let r = (try? scanner.scan(root: URL(fileURLWithPath: root), progress: { p in
                    Task { @MainActor in
                        if self.scanCancel === cancel { self.activity = "Scanning \((p.root as NSString).lastPathComponent): \(p.filesSeen.formatted()) files" }
                    }
                }, isCancelled: { cancel.isSet })) ?? ScanResult()
                total.added += r.added; total.changed += r.changed; total.unchanged += r.unchanged
                total.removed += r.removed; total.failed += r.failed; total.inCloud += r.inCloud
                if let s = r.stopped { total.stopped = s; break }
            }
            let summary = total, stopped = cancel.isSet
            await MainActor.run {
                self.activity = nil
                self.scanCancel = nil
                self.refreshFolderProgress()
                self.refreshProcessOnce()
                defer {
                    // A folder added while this scan ran is scanned now.
                    if self.rescanAfterThis {
                        self.rescanAfterThis = false
                        DispatchQueue.main.async { self.scanAll() }
                    }
                }
                if let s = summary.stopped {
                    self.lastMessage = "Scan stopped: " + s
                    self.reloadFromIndex()
                    return
                }
                if stopped {
                    self.lastMessage = "Scan stopped. What was found so far is kept; the next scan carries on."
                    self.reloadFromIndex()
                    return
                }
                self.reloadFromIndex()
                self.reloadScanUnits()
                self.refreshProtection()
                self.lastMessage = "Scan finished: \(summary.added) new, \(summary.changed) changed, \(summary.removed) gone, \(summary.unchanged) unchanged."
                    + (summary.inCloud > 0 ? " \(summary.inCloud) are only in iCloud and were not downloaded." : "")
                self.startBackgroundWork()
                self.refreshThumbnailCache()
                self.checkFolderAccess()
                self.applyWatchActionsWhenIdle()
            }
        }
    }

    /// Notices folders macOS refused (Privacy & Security > Files and Folders) and says how to allow them.
    func checkFolderAccess() {
        let sources = config.folders.filter { $0.role != .backup }.map(\.path)
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        deniedFolders = FolderAccess.deniedFolders(sources, home: home)
        if !deniedFolders.isEmpty && config.isSetUp {
            lastMessage = "macOS didn't let Hearthbox read \(deniedFolders.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")). Settings > General shows how to allow it."
        }
    }

    // MARK: Background queue (phase 2)

    /// The counts are queries over every file, so they are read in the background.
    func refreshQueueCounts() {
        queueStep(phase: nil, waiting: queue.waitingForLowPower, reloadPhotos: false, force: true)
    }

    /// Fingerprints queued files, then lets the AI read queued documents, in small batches at
    /// low priority. Progress is in the database, so it resumes after a restart. Waits while
    /// Low Power Mode is on; stops when paused or when the queue is empty.
    func startBackgroundWork() {
        guard config.isSetUp, queueTask == nil, !config.backgroundPaused else { return }
        // The counts are read in the background: start once they are in.
        guard queue.hasWork else {
            pendingQueueStart = true
            refreshQueueCounts()
            return
        }
        let index = self.index
        let learned = (try? index.learnedTopics()) ?? [:]
        let classifier = Classifiers.best(learned: learned)
        aiEngineName = classifier.engineName
        let topics = config.topics
        let libraryRoot = config.documentLibraryRoot
        let faceScanner = faceEngine.map { FaceScanner(store: FaceStore(index: index), engine: $0) }
        let thumbnailMaker = self.thumbnailMaker
        let shotScanner = ShotScanner(store: ShotStore(index: index), analyzer: VisionShotAnalyzer())
        let placeNamer = PlaceNamer(store: PlaceStore(index: index), naming: ApplePlaceNaming())
        let excluded = config.searchExcludedFolders
        var indexer = SearchIndexer(store: SearchStore(index: index), excludedFolders: excluded,
                                          spotlight: SystemSpotlight.shared, spotlightEnabled: config.spotlightEnabled,
                                          thumbnails: ThumbnailCache.shared.store)
        indexer.spotlightIncludesSensitive = config.spotlightIncludesSensitive
        let contentScanner = PhotoContentScanner(store: PhotoContentStore(index: index), analyzer: VisionPhotoContentAnalyzer(),
                                                 excludedFolders: excluded)
        let textScanner = DocumentTextScanner(store: DocumentTextStore(index: index), excludedFolders: excluded)
        let scheduler = config.backgroundScheduler
        let searchIndexer = indexer
        let poolEngine = makePoolEngine()
        let poolOtherFilesDue = HourlyGate()
        let box = WeakModel(self)
        queue.running = true
        queueTask = Task.detached(priority: .background) {
            let cancelled: @Sendable () -> Bool = { Task.isCancelled }
            let fingerprinter = Fingerprinter(index: index)
            let mediaKinds = Set(FileKind.allCases).subtracting([.document])
            var batches = 0

            /// One batch of a job. Returns how much it did. Each job belongs to one lane, so with two
            /// lanes no file is worked on twice; the database serializes access (WAL, one lock).
            @Sendable func step(_ job: BackgroundJob, _ boosted: Bool, lane: BackgroundJob.Lane?) async -> Int {
                let more = boosted ? 2 : 1
                await box.model?.laneStarted(lane ?? job.lane, job: job, twoLanes: lane != nil)
                switch job {
                case .fingerprintDocuments, .fingerprintMedia:
                    let kinds: Set<FileKind> = job == .fingerprintDocuments ? [.document] : mediaKinds
                    let n = (try? fingerprinter.fingerprintQueued(limit: 40 * more, kinds: kinds, isCancelled: cancelled)) ?? 0
                    if n > 0 { await box.model?.queueStep(phase: .fingerprinting, waiting: false, reloadPhotos: false) }
                    return n
                case .searchIndex:
                    let n = (try? searchIndexer.step(limit: 300 * more)) ?? 0
                    if n > 0 { await box.model?.queueStep(phase: .searchIndex, waiting: false, reloadPhotos: false) }
                    return n
                case .thumbnails:
                    guard thumbnailMaker.remainingIfKnown() != nil else { return 0 }
                    let n = thumbnailMaker.step(limit: 24 * more)
                    if n > 0 { await box.model?.queueStep(phase: .thumbnails, waiting: false, reloadPhotos: false) }
                    return n
                case .aiReading:
                    guard ((try? index.pendingAnalysisCount()) ?? 0) + ((try? index.pendingPersonMatchCount()) ?? 0) > 0 else { return 0 }
                    // Profiles are read each round so edits on the Family screen apply straight away.
                    let organizer = DocumentOrganizer(classifier: classifier, topics: topics,
                                                      people: (try? index.profiles()) ?? [], peopleVersion: index.peopleVersion)
                    await box.model?.queueStep(phase: .reading, waiting: false, reloadPhotos: false, force: true)
                    let n = (try? await organizer.analyzeQueued(index: index, limit: 4 * more, libraryRoot: libraryRoot,
                                                                isCancelled: cancelled)) ?? 0
                    if n > 0 { await box.model?.queueStep(phase: .reading, waiting: false, reloadPhotos: false) }
                    return n
                case .faces:
                    guard let faceScanner else { return 0 }
                    let n = (try? await faceScanner.step(limit: 16 * more)) ?? 0
                    if n > 0 { await box.model?.queueStep(phase: .faces, waiting: false, reloadPhotos: false) }
                    return n
                case .scoring:
                    // The last step builds the stacks; show them straight away (not throttled).
                    let buildsStacks = shotScanner.store.stacksNeedRebuild && ((try? shotScanner.store.pendingCount()) ?? 1) == 0
                    let n = (try? shotScanner.step(limit: 8 * more)) ?? 0
                    if n > 0 { await box.model?.queueStep(phase: .scoring, waiting: false, reloadPhotos: false, force: buildsStacks) }
                    return n
                case .videoDurations:
                    guard let vids = try? index.videosNeedingDuration(limit: 8 * more), !vids.isEmpty else { return 0 }
                    for v in vids {
                        let seconds = try? await AVURLAsset(url: v.url).load(.duration).seconds
                        try? index.setDuration(seconds.flatMap { $0.isFinite ? $0 : nil }, for: v)
                    }
                    return vids.count
                case .documentText:
                    let n = (try? textScanner.step(limit: 2 * more, isCancelled: cancelled)) ?? 0
                    if n > 0 { await box.model?.queueStep(phase: .documentText, waiting: false, reloadPhotos: false) }
                    return n
                case .importantDates:
                    let n = (try? ImportantDateStore(index: index).step(limit: 200 * more)) ?? 0
                    if n > 0 { await box.model?.importantDatesChanged() }
                    return n
                case .photoContent:
                    let n = (try? contentScanner.step(limit: 4 * more, isCancelled: cancelled)) ?? 0
                    if n > 0 { await box.model?.queueStep(phase: .photoContent, waiting: false, reloadPhotos: false) }
                    return n
                case .pool:
                    // Other files (a walk of the folders) at most once an hour.
                    let walk = poolOtherFilesDue.checkAndSet()
                    guard let poolEngine, let r = try? poolEngine.step(limit: 20 * more, verifyLimit: 20 * more, otherFiles: walk, isCancelled: cancelled),
                          r.didWork else { return 0 }
                    await box.model?.poolStepped(r)
                    return r.copied + r.moved + r.relocated + r.repaired + r.retired + 1
                case .places:
                    // One area at a time and slowly (the geocoder is rate-limited).
                    guard placeNamer.failures < 5, ((try? PlaceStore(index: index).pendingKeys(limit: 1)) ?? []).isEmpty == false else { return 0 }
                    if ((try? await placeNamer.step()) ?? 0) > 0 {
                        await box.model?.queueStep(phase: .places, waiting: false, reloadPhotos: false)
                    } else {
                        try? await Task.sleep(nanoseconds: 1_600_000_000)
                    }
                    return 1
                }
            }

            var round = 0
            while !Task.isCancelled {
                // A full disk: every write would fail and the queue would spin. Stop with a message.
                if DiskSpace.isLow(LibraryConfig.supportDirectory.path) {
                    await MainActor.run { box.model?.lastMessage = DiskSpace.fullMessage(LibraryConfig.supportDirectory.path) }
                    break
                }
                let power = PowerState.current
                if power.lowPowerMode {
                    await box.model?.queueStep(phase: nil, waiting: true, reloadPhotos: false)
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    continue
                }
                round += 1
                let n = round
                let worked: Bool
                if scheduler.lanes(power: power) == 2 {
                    // Faster: a document lane and a photo lane at the same time.
                    async let docs = scheduler.round(n, lane: .documents, isCancelled: { Task.isCancelled }) { job, boosted in
                        await step(job, boosted, lane: .documents)
                    }
                    async let media = scheduler.round(n, lane: .photos, isCancelled: { Task.isCancelled }) { job, boosted in
                        await step(job, boosted, lane: .photos)
                    }
                    let (d, m) = await (docs, media)
                    worked = d || m
                } else {
                    worked = await scheduler.round(n, isCancelled: { Task.isCancelled }) { job, boosted in
                        await step(job, boosted, lane: nil)
                    }
                }
                batches += 1
                if batches % 25 == 0 { await box.model?.queueStep(phase: nil, waiting: false, reloadPhotos: true) }
                if !worked { break }
            }
            await box.model?.queueStopped()
        }
    }

    /// Which job each lane is on, for the status label and Today.
    private func laneStarted(_ lane: BackgroundJob.Lane, job: BackgroundJob, twoLanes: Bool) {
        var q = queue
        if twoLanes { q.lanes[lane] = job } else { q.lanes = [lane: job] }
        q.twoLanes = twoLanes
        if q != queue { queue = q }
    }

    private var lastQueueUpdate = Date.distantPast

    /// Updates progress at most about once a second, so the window is not redrawn for every batch.
    fileprivate func queueStep(phase: QueueProgress.Phase?, waiting: Bool, reloadPhotos: Bool, force: Bool = false) {
        let phaseChanged = (phase != nil && phase != queue.phase) || waiting != queue.waitingForLowPower
        guard force || phaseChanged || reloadPhotos || Date().timeIntervalSince(lastQueueUpdate) >= 1 else { return }
        lastQueueUpdate = Date()
        guard !countingQueue || force else { return }
        countingQueue = true
        // The counts are database queries over every file: read in the background, shown together.
        let index = self.index, withFaces = faceEngine != nil, places = config.lookUpPlaceNames
        let thumbs = thumbnailMaker, prefixes = config.reviewPrefixes
        let scores = phase == .scoring || phase == .places || phaseChanged
        Task.detached(priority: .utility) {
            var c = QueueProgress()
            c.totalFiles = (try? index.count()) ?? -1
            c.pendingFingerprints = (try? index.pendingFingerprintCount()) ?? -1
            c.totalDocuments = (try? index.count(kind: .document)) ?? -1
            c.pendingDocuments = ((try? index.pendingAnalysisCount()) ?? 0) + ((try? index.pendingPersonMatchCount()) ?? 0)
            c.totalPhotos = (try? index.count(kind: .photo)) ?? -1
            c.pendingFaces = withFaces ? ((try? FaceStore(index: index).pendingCount()) ?? -1) : 0
            if scores {
                c.pendingScores = (try? ShotStore(index: index).pendingCount()) ?? -1
                c.stacksPending = ShotStore(index: index).stacksNeedRebuild
                c.pendingPlaces = places ? ((try? PlaceStore(index: index).pendingCount()) ?? -1) : 0
            }
            c.pendingSearch = (try? SearchStore(index: index).pendingCount()) ?? -1
            c.pendingPhotoContent = (try? PhotoContentStore(index: index).pendingCount()) ?? -1
            c.pendingDocumentText = (try? DocumentTextStore(index: index).pendingCount()) ?? -1
            let t = thumbs.remainingIfKnown()
            let photos: [IndexedFile]? = reloadPhotos
                ? ((try? index.files(kind: .photo)).map { all in prefixes.isEmpty ? all : all.filter { f in !prefixes.contains { f.path.hasPrefix($0) } } })
                : nil
            await MainActor.run {
                self.countingQueue = false
                var q = self.queue
                q.phase = phase ?? q.phase
                q.waitingForLowPower = waiting
                func pick(_ v: Int, _ old: Int) -> Int { v < 0 ? old : v }
                q.totalFiles = pick(c.totalFiles, q.totalFiles)
                q.pendingFingerprints = pick(c.pendingFingerprints, q.pendingFingerprints)
                q.totalDocuments = pick(c.totalDocuments, q.totalDocuments)
                q.pendingDocuments = c.pendingDocuments
                q.totalPhotos = pick(c.totalPhotos, q.totalPhotos)
                q.pendingFaces = pick(c.pendingFaces, q.pendingFaces)
                if let t { q.pendingThumbnails = t.total - t.done }
                if scores {
                    q.pendingScores = pick(c.pendingScores, q.pendingScores)
                    q.stacksPending = c.stacksPending
                    q.pendingPlaces = pick(c.pendingPlaces, q.pendingPlaces)
                }
                q.pendingSearch = pick(c.pendingSearch, q.pendingSearch)
                q.pendingPhotoContent = pick(c.pendingPhotoContent, q.pendingPhotoContent)
                q.pendingDocumentText = pick(c.pendingDocumentText, q.pendingDocumentText)
                if q != self.queue { self.queue = q }  // one change notification instead of four
                if self.pendingQueueStart {
                    self.pendingQueueStart = false
                    if q.hasWork { self.startBackgroundWork() }
                }
                if phase == .reading && !force { self.reloadDocumentSuggestions() }
                if phase == .faces && (q.pendingFaces == 0 || self.faceGroups.isEmpty) { self.reloadFaces() }
                if (phase == .scoring && q.pendingScores == 0) || phase == .places { self.reloadPhotoExtras() }
                if let photos { self.photos = photos }
            }
        }
    }

    private var countingQueue: Bool {
        get { countingQueueFlag }
        set { countingQueueFlag = newValue }
    }

    private func queueStopped() {
        queueTask = nil
        queue.running = false
        queue.phase = nil
        queue.waitingForLowPower = false
        queue.lanes = [:]
        reloadFromIndex()
        reloadImportantDates()
    }

    func pauseBackgroundWork() {
        config.backgroundPaused = true
        saveConfig()
        queueTask?.cancel()
        stopWatching()
    }

    func resumeBackgroundWork() {
        config.backgroundPaused = false
        saveConfig()
        startBackgroundWork()
        startWatching()
    }

    // MARK: Photos

    func organizePhotos() {
        guard let root = config.photoLibraryRoot else { lastMessage = "Choose a library folder first."; return }
        // Videos go with the photos, by the same dates. A Live Photo's movie follows its photo.
        // With a Videos base, videos go there (same dates); a Live Photo's movie stays with its photo.
        let moves = PhotoOrganizer.plan(photos + videos, layout: config.photoLayout, libraryRoot: root, videoRoot: config.videoLibraryRoot,
                                        eventNames: config.eventNames, renameByDate: config.renamePhotosByDate)
        applyMoves(moves, title: "Organize photos and videos", label: "Organized photos and videos",
                   newRoots: libraryNewRoots)
    }

    // MARK: Duplicates

    /// Only photos with a fingerprint are compared; the rest join once the queue reaches them.
    func findDuplicates() {
        photos = outsideReview((try? index.files(kind: .photo)) ?? photos)
        let all = (try? index.files()) ?? photos
        let waiting = all.filter { $0.sha256.isEmpty }.count
        activity = "Looking for duplicate files…"
        Task.detached(priority: .userInitiated) {
            let groups = DuplicateFinder().findAllGroups(in: all)
            await MainActor.run {
                self.duplicateGroups = groups
                self.activity = nil
                if waiting > 0 {
                    self.lastMessage = "\(waiting.formatted()) files are still being fingerprinted and were not compared yet."
                }
            }
        }
    }

    /// Lets the user pick a different copy to keep in a group.
    func keep(_ file: IndexedFile, in group: DuplicateGroup) {
        guard let i = duplicateGroups.firstIndex(of: group) else { return }
        let all = group.all
        duplicateGroups[i].keep = file
        duplicateGroups[i].extras = all.filter { $0.path != file.path }
    }

    func skip(_ group: DuplicateGroup) {
        duplicateGroups.removeAll { $0 == group }
    }

    func moveExtrasToReview(_ groups: [DuplicateGroup]) {
        guard let review = config.reviewRoot else { lastMessage = "Add a folder first."; return }
        let moves = DuplicateFinder.reviewMoves(for: groups, reviewRoot: review)
        let done = Set(groups.map(\.id))
        applyMoves(moves, title: "Move extra copies", label: "Moved \(moves.count) extra copies to Review") { [weak self] in
            self?.duplicateGroups.removeAll { done.contains($0.id) }
        }
    }

    // MARK: Documents

    /// Rows for the Documents screen, built from what the background AI stored. Choices the user
    /// already made in this session are kept while new results stream in.
    func reloadDocumentSuggestions() {
        let index = self.index
        Task.detached(priority: .userInitiated) {
            let analyses = (try? index.analyses()) ?? [:]
            await MainActor.run { self.applyDocumentSuggestions(analyses) }
        }
    }

    private func applyDocumentSuggestions(_ analyses: [String: DocumentAnalysis]) {
        let previous = Dictionary(documentSuggestions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let libraryRoot = config.documentLibraryRoot
        let topics = config.topics
        documentSuggestions = documents.compactMap { f in
            guard let a = analyses[f.path], a.fileModified == f.modified,
                  a.suggestion.engine != DocumentOrganizer.alreadySortedEngine,
                  !DocumentOrganizer.isSorted(f, libraryRoot: libraryRoot, topics: topics) else { return nil }
            var s = DocumentSuggestion.from(f, analysis: a)
            if let p = previous[f.path], p.suggestion == s.suggestion {
                s.chosenTopic = p.chosenTopic
                s.approved = p.approved
                s.newName = p.newName
                s.renameApproved = p.renameApproved
            }
            return s
        }
    }

    /// The user picked who a document is about. Saved, so later profile edits do not overwrite it.
    func setPerson(_ personID: Int64?, for s: DocumentSuggestion) {
        guard let i = documentSuggestions.firstIndex(where: { $0.id == s.id }) else { return }
        documentSuggestions[i].chosenPersonID = personID
        documentSuggestions[i].personSource = .user
        try? index.setPerson(personID, source: PersonSource.user.rawValue, forDocument: s.file.path)
    }

    /// Starts the AI on documents not read yet (resuming if paused).
    func suggestTopics() {
        if config.backgroundPaused { resumeBackgroundWork() } else { startBackgroundWork() }
    }

    /// Forgets every AI result and reads all documents again in the background.
    func readAllAgain() {
        queueTask?.cancel()
        try? index.clearAnalyses()
        documentSuggestions = []
        Task {
            while queueTask != nil { try? await Task.sleep(nanoseconds: 200_000_000) }
            suggestTopics()
        }
    }

    func setNewName(_ name: String, for s: DocumentSuggestion) {
        guard let i = documentSuggestions.firstIndex(where: { $0.id == s.id }) else { return }
        documentSuggestions[i].newName = name
        documentSuggestions[i].renameApproved = !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func setRenameApproved(_ approved: Bool, for s: DocumentSuggestion) {
        guard let i = documentSuggestions.firstIndex(where: { $0.id == s.id }) else { return }
        documentSuggestions[i].renameApproved = approved
    }

    func setTopic(_ topic: String, for s: DocumentSuggestion) {
        guard let i = documentSuggestions.firstIndex(where: { $0.id == s.id }) else { return }
        documentSuggestions[i].chosenTopic = topic
        documentSuggestions[i].approved = topic != Topics.needsYourCall
        // Learn from corrections so similar files go to the same place next time.
        if topic != s.suggestion.topic, topic != Topics.needsYourCall {
            for k in DocumentOrganizer.learnableKeywords(fromFileName: s.file.name) {
                try? index.rememberTopic(topic, forKeyword: k)
            }
        }
    }

    func setApproved(_ approved: Bool, for s: DocumentSuggestion) {
        guard let i = documentSuggestions.firstIndex(where: { $0.id == s.id }) else { return }
        documentSuggestions[i].approved = approved
    }

    func applyApprovedDocuments() {
        guard let root = config.documentLibraryRoot else { lastMessage = "Choose a library folder first."; return }
        let moves = DocumentOrganizer.plan(documentSuggestions, libraryRoot: root, layout: config.documentLayout,
                                           personNames: personNames, tagInFinder: config.tagDocumentsInFinder)
        let movedIDs = Set(moves.map(\.from))
        applyMoves(moves, title: "Sort documents", label: "Sorted \(moves.count) documents",
                   newRoots: libraryNewRoots) { [weak self] in
            self?.documentSuggestions.removeAll { movedIDs.contains($0.id) }
        }
    }

    // MARK: Moves and undo

    /// Shows the plan preview; nothing changes until the user confirms it.
    func applyMoves(_ moves: [PlannedMove], title: String = "Review changes", label: String,
                    newRoot: String? = nil, then: (() -> Void)? = nil) {
        applyMoves(moves, title: title, label: label, newRoots: newRoot.map { [$0] } ?? [], then: then)
    }

    /// Moves into the library join the base that holds them (`newRoots`).
    func applyMoves(_ moves: [PlannedMove], title: String = "Review changes", label: String,
                    newRoots: [String], then: (() -> Void)? = nil) {
        // Live Photos, RAW+JPEG pairs and sidecars (.aae, .xmp) move and rename as one.
        let moves = AssetGroups.expand(moves)
        guard !moves.isEmpty else { lastMessage = "Nothing to change."; return }
        let summary = PlanSummary.make(moves, libraryRoot: config.libraryPath)
        let plan = PendingPlan(title: title, summary: summary, moves: moves, label: label, newRoots: newRoots,
                               sizes: nil, then: then)
        pendingPlan = plan
        // Sizes and free space are read in the background and shown when ready.
        let ctx = previewContext
        Task.detached(priority: .userInitiated) {
            let sizes = AppModel.movePreview(moves, ctx)
            await MainActor.run {
                guard let sizes, self.pendingPlan?.id == plan.id else { return }
                self.pendingPlan?.sizes = sizes
            }
        }
    }

    /// Applies the plan, or only `moves` when the user unticked some folders or files in the preview.
    func confirmPlan(_ plan: PendingPlan, moves chosen: [PlannedMove]? = nil) {
        pendingPlan = nil
        let picked = chosen ?? plan.moves, newRoots = plan.newRoots, then = plan.then
        let label = chosen == nil || chosen?.count == plan.moves.count ? plan.label : plan.label + " (\(picked.count) of \(plan.moves.count))"
        guard !picked.isEmpty else { lastMessage = "Nothing changed: every file was unticked."; return }
        // Folders another Mac looks after: sent there as a request.
        let moves = splitByOwner(picked, label: label)
        guard !moves.isEmpty else { return }
        activity = "Changing files…"
        let index = self.index
        Task.detached {
            let report = try? FileMover(index: index).apply(moves, newRoots: newRoots, label: label)
            await MainActor.run {
                self.activity = nil
                self.lastUndoBatch = report?.batch
                let skipped = report?.skipped.count ?? moves.count
                self.lastMessage = label + (skipped > 0 ? " (\(skipped) skipped)" : "") + ". Undo puts everything back."
                then?()
                self.reloadFromIndex()
            }
        }
    }

    func undoLast() {
        guard let batch = lastUndoBatch else { return }
        undo(batch: batch)
    }

    /// Puts every file of a batch back where it was (History and Undo Last Move).
    func undo(batch: String) {
        let n = (try? FileMover(index: index).undo(batch: batch)) ?? 0
        if lastUndoBatch == batch { lastUndoBatch = nil }
        lastMessage = "Undid \(n) changes: files are back where they were, with their old names and tags."
        reloadFromIndex()
    }

    // MARK: Family

    func saveProfile(_ p: FamilyProfile) {
        do {
            _ = try index.saveProfile(p)
            profiles = try index.profiles()
            lastMessage = "Saved \(p.name). Documents will be matched to people again in the background."
            startBackgroundWork()
        } catch { lastMessage = "Could not save: \(error.localizedDescription)" }
    }

    func deleteProfile(_ p: FamilyProfile) {
        try? index.deleteProfile(id: p.id)
        profiles = (try? index.profiles()) ?? []
        reloadDocumentSuggestions()
        reloadFaces()
        startBackgroundWork()
    }

    // MARK: People in photos

    func reloadFaces() {
        guard faceEngine != nil else { return }
        let store = FaceStore(index: index), names = personNames
        Task.detached(priority: .userInitiated) {
            let groups = (try? store.groups()) ?? []
            let people = (try? store.peopleByPhoto(names: names)) ?? [:]
            await MainActor.run { self.faceGroups = groups; self.peopleByPhoto = people }
        }
    }

    /// Names a face group: links it to an existing family member, or creates a profile with that name.
    func name(_ group: FaceGroup, as name: String, existing: FamilyProfile? = nil) {
        var personID = existing?.id
        if personID == nil {
            let n = name.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { return }
            if let match = profiles.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
                personID = match.id
            } else {
                personID = try? index.saveProfile(FamilyProfile(name: n)).id
            }
        }
        guard let personID else { return }
        try? FaceStore(index: index).assign(group, to: personID)
        profiles = (try? index.profiles()) ?? profiles
        reloadFaces()
    }

    func merge(_ other: FaceGroup, into target: FaceGroup) {
        let store = FaceStore(index: index)
        if let p = target.personID ?? other.personID {
            try? store.merge(other, into: target, personID: p)
        } else {
            lastMessage = "Name one of the two groups first, then merge."
            return
        }
        reloadFaces()
    }

    func removeFace(_ face: DetectedFace) {
        try? FaceStore(index: index).exclude(faceID: face.faceID)
        reloadFaces()
    }

    func forgetName(_ group: FaceGroup) {
        guard let p = group.personID else { return }
        try? FaceStore(index: index).unname(personID: p)
        reloadFaces()
    }

    /// Adds each named person as a Finder tag on their photos (after the plan preview; undoable).
    func tagPhotosWithPeople() {
        let moves = peopleByPhoto.sorted { $0.key < $1.key }.map { PlannedMove(from: $0.key, to: $0.key, addTags: $0.value) }
        applyMoves(moves, title: "Tag photos with people", label: "Tagged \(moves.count) photos with people in Finder")
    }

    // MARK: Clean-up and space

    nonisolated static var cleanupFolders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent("Downloads"), home.appendingPathComponent("Desktop")]
    }

    func scanCleanup() {
        guard activity == nil else { return }
        activity = "Looking through Downloads and Desktop…"
        Task.detached(priority: .userInitiated) {
            let found = CleanupScanner().scan(folders: Self.cleanupFolders)
            await MainActor.run {
                self.cleanupCandidates = found
                self.cleanupScanned = true
                self.activity = nil
            }
        }
    }

    func moveCleanupToReview(_ items: [CleanupCandidate]) {
        guard let review = config.reviewRoot else { lastMessage = "Add a folder first."; return }
        let ids = Set(items.map(\.id))
        applyMoves(CleanupScanner.reviewMoves(items, reviewRoot: review), title: "Clean up",
                   label: "Moved \(items.count) files to the Review folder") { [weak self] in
            self?.cleanupCandidates.removeAll { ids.contains($0.id) }
        }
    }

    func sortCleanupIntoLibrary(_ items: [CleanupCandidate]) {
        let moves = CleanupScanner.libraryMoves(items, photoRoot: config.photoLibraryRoot, documentRoot: config.documentLibraryRoot,
                                                videoRoot: config.videoLibraryRoot)
        let moved = Set(moves.map(\.from))
        applyMoves(moves, title: "Sort into library", label: "Sorted \(moves.count) files into your library",
                   newRoots: libraryNewRoots) { [weak self] in
            self?.cleanupCandidates.removeAll { moved.contains($0.id) }
        }
    }

    func spaceReport() -> SpaceReport {
        SpaceReport.make(files: (try? index.files()) ?? [], duplicates: duplicateGroups, cleanup: cleanupCandidates)
    }

    // MARK: Backup

    var backupDestination: String? {
        guard let b = config.backupFolder, FileManager.default.fileExists(atPath: b.path) else { return nil }
        return b.path
    }

    func refreshBackupStatus() {
        let engine = BackupEngine(index: index), roots = config.sourceRoots
        let main = config.backupFolder?.path, extras = config.extraBackupFolders
        guard main != nil || !extras.isEmpty else { backupStatus = nil; extraBackupStatuses = [:]; return }
        // Goes through every indexed file: in the background.
        Task.detached(priority: .utility) {
            let status = main.flatMap { try? engine.status(roots: roots, destRoot: $0) }
            var extra: [String: BackupStatus] = [:]
            for p in extras { extra[p] = try? engine.status(roots: roots, destRoot: p) }
            await MainActor.run { self.backupStatus = status; self.extraBackupStatuses = extra }
        }
    }

    /// Backup destinations that can be written now (drive plugged in, folder there).
    var availableBackupPaths: [String] { config.backupPaths.filter { FileManager.default.fileExists(atPath: $0) } }

    func addExtraBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Choose a second place for a copy: another drive, or a folder iCloud Drive or Google Drive keeps in sync"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.standardizedFileURL.path
        guard !config.backupPaths.contains(path) else { return }
        if config.sourceRoots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            lastMessage = "That folder is inside a folder Hearthbox looks after. Choose a folder outside your library."
            return
        }
        config.extraBackupFolders.append(path)
        saveConfig()
        refreshBackupStatus()
    }

    func removeExtraBackupFolder(_ path: String) {
        config.extraBackupFolders.removeAll { $0 == path }
        saveConfig()
        refreshBackupStatus()
    }

    /// `toChosenDrive`: back up to the drive chosen on the Backup screen even when a backup pool
    /// is set up (before 1.3.0 the pool always took over and the chosen drive got nothing).
    func runBackup(toChosenDrive: Bool = false) {
        // With a pool, Back Up Now (and a drive being plugged in) fills the pool.
        if config.backupsMigrated { runBackupTargets(); return }
        if !poolMembers.isEmpty && !toChosenDrive { runPoolNow(); return }
        let dests = availableBackupPaths
        guard !dests.isEmpty else {
            lastMessage = "Plug in your backup drive first."
            return
        }
        guard activity == nil else { return }
        activity = "Backing up…"
        activityProgress = 0
        let roots = config.sourceRoots
        let index = self.index
        let verify = min(1, max(0.001, config.backupVerifyFraction))
        let allFiles = config.backupAllFiles
        let policy = config.pruneVersions ? config.versionPolicy : nil
        let codeProjects = config.backupCodeProjects
        let excluded = roots.reduce(into: Set<String>()) { $0.formUnion(config.excludedPaths(whenScanning: $1)) }
            .union([LibraryConfig.supportDirectory.path])
        Task.detached(priority: .utility) {
            var total = BackupReport()
            var anyFailed = false
            for (n, dest) in dests.enumerated() {
                let where_ = dests.count > 1 ? " (\(n + 1) of \(dests.count))" : ""
                let report = try? BackupEngine(index: index).run(roots: roots, destRoot: dest, verifyFraction: verify, allFiles: allFiles,
                                                                 codeProjects: codeProjects, excludedPaths: excluded, versionPolicy: policy) { done, count, _ in
                    Task { @MainActor in
                        self.activity = "Backing up\(where_): \(done) of \(count)"
                        self.activityProgress = Double(done) / Double(max(count, 1))
                    }
                }
                guard let r = report else { anyFailed = true; continue }
                total.copied += r.copied; total.relocated += r.relocated; total.verified += r.verified
                total.mismatched += r.mismatched; total.failed += r.failed; total.inCloud = max(total.inCloud, r.inCloud)
                total.versionsMigrated += r.versionsMigrated; total.versionsPruned += r.versionsPruned
            }
            let r = total, failedPlace = anyFailed
            await MainActor.run {
                self.activity = nil
                self.activityProgress = nil
                if failedPlace && r.copied + r.verified == 0 {
                    self.lastMessage = "Backup failed."
                    self.post(Notices.backupFailed("The backup drive could not be written to. Check that it is plugged in and has space."))
                } else {
                    var msg = "Backup done: \(r.copied) copied, \(r.relocated) moved, \(r.verified) checked."
                    if !r.mismatched.isEmpty { msg += " \(r.mismatched.count) damaged copies will be copied again next time." }
                    if !r.failed.isEmpty { msg += " \(r.failed.count) could not be copied." }
                    if r.inCloud > 0 { msg += " \(r.inCloud) only in iCloud were skipped." }
                    if r.versionsMigrated > 0 { msg += " \(r.versionsMigrated) older copies were moved to Versions." }
                    if failedPlace { msg += " One backup place could not be written to." }
                    self.lastMessage = msg
                    self.post(Notices.backupFinished(copied: r.copied, checked: r.verified, failed: r.failed.count + (failedPlace ? 1 : 0)))
                }
                self.refreshBackupStatus()
                self.refreshProtection()
            }
        }
    }

    /// Copies files or folders back from a backup, never over an existing file; one History entry Undo can take back.
    func restoreFromBackup(_ items: [String], destRoot: String, into folder: String?) {
        guard activity == nil else { return }
        let index = self.index, roots = config.sourceRoots
        activity = "Restoring…"
        Task.detached(priority: .userInitiated) {
            let restorer = BackupRestorer(index: index)
            let plan = restorer.plan(items, destRoot: destRoot, roots: roots, into: folder)
            let label = "Restored \(plan.count) file\(plan.count == 1 ? "" : "s") from backup"
            let report = try? restorer.restore(plan, label: label)
            await MainActor.run {
                self.activity = nil
                guard let report else { self.lastMessage = "Restore failed."; return }
                var msg = "\(label.replacingOccurrences(of: "Restored \(plan.count)", with: "Restored \(report.restored)"))."
                if !report.failed.isEmpty { msg += " \(report.failed.count) could not be restored." }
                if plan.contains(where: { $0.to != BackupBrowser.originalPath(of: $0.from, destRoot: destRoot, roots: roots) && folder == nil }) {
                    msg += " Files that are still on your Mac were restored next to them with (2) in the name."
                }
                msg += " History can undo it."
                self.lastMessage = msg
                // The index picks the files up as if the folder watcher saw them.
                self.handleWatchEvents(plan.map { WatchEvent(path: $0.to) })
                self.history = (try? FileMover(index: index).history()) ?? self.history
            }
        }
    }

    private func watchForBackupDrive() {
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            let mounted = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.standardizedFileURL.path
            Task { @MainActor in
                guard let self, self.config.autoBackupWhenDriveConnected else { return }
                if self.config.backupsMigrated {
                    // Only when a Backup 1 or 2 drive itself was plugged in, and there is something to back up.
                    guard let m = mounted, let slot = [1, 2].first(where: { self.backupTarget($0)?.drive == m }) else { return }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    while self.activity != nil { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                    if self.config.hasLibrary { self.runBackupTargets(slot) }
                    return
                }
                guard !self.availableBackupPaths.isEmpty else { return }
                self.scanAll()
                // Give the scan a head start; runBackup waits if a scan is still running.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                while self.activity != nil { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                self.runBackup()
            }
        }
    }
}

/// A stop request shared with background work.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
