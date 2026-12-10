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
    let newRoot: String?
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
    var waitingForLowPower = false

    var hasWork: Bool { pendingFingerprints > 0 || pendingDocuments > 0 || pendingFaces > 0 || pendingThumbnails > 0
        || pendingScores > 0 || pendingPlaces > 0 || stacksPending || pendingSearch > 0 || pendingPhotoContent > 0
        || pendingDocumentText > 0 || pendingDates > 0 }

    /// "Fingerprinting 1,203 of 48,000" / "AI reading documents 210 of 3,100".
    func label(paused: Bool) -> String? {
        guard hasWork else { return nil }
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
        return paused ? "Paused · " + text : text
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
    private var accessedURLs: [URL] = []
    private var mountObserver: NSObjectProtocol?
    var queueTask: Task<Void, Never>?
    /// Makes grid thumbnails ahead of time in the background queue.
    let thumbnailMaker: ThumbnailPregenerator

    init() {
        config = LibraryConfig.load()
        let dbURL = LibraryConfig.supportDirectory.appendingPathComponent("index.sqlite")
        do {
            index = try FileIndex(path: dbURL.path)
        } catch {
            // Fall back to memory so the app still opens; the user sees the error.
            index = try! FileIndex.inMemory()
            lastMessage = "Could not open the library index: \(error.localizedDescription)"
        }
        // A crash between moving a file and recording it leaves a pending journal row: finish or drop it.
        _ = try? FileMover(index: index).reconcile()
        faceEngine = FaceEngines.system(dataDirectory: LibraryConfig.supportDirectory)
        thumbnailMaker = ThumbnailPregenerator(store: ThumbnailCache.shared.store, index: index)
        // No face grouping before macOS 27: a People selection saved on another Mac opens the library.
        if faceEngine == nil && screen == .people { screen = .library }
        resolveBookmarks()
        restoreLastUndo()
        reloadFromIndex()
        watchForBackupDrive()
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
    static func externalVolumes() -> [URL] {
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
        config.libraryPath = url.standardizedFileURL.path
        saveConfig()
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

    func reloadFromIndex() {
        photos = outsideReview((try? index.files(kind: .photo)) ?? [])
        videos = outsideReview((try? index.files(kind: .video)) ?? [])
        documents = outsideReview((try? index.files(kind: .document)) ?? [])
        reloadPhotoExtras()
        profiles = (try? index.profiles()) ?? []
        refreshQueueCounts()
        reloadDocumentSuggestions()
        reloadFaces()
        refreshBackupStatus()
        reloadHistory()
        cloudOnlyCount = (try? index.cloudCount()) ?? 0
        if config.includeApplePhotos && !applePhotos.isEmpty { recomputeAlreadyInPhotos() }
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
        let excluded = Dictionary(uniqueKeysWithValues: roots.map { ($0, config.excludedPaths(whenScanning: $0)) })
        Task.detached(priority: .userInitiated) {
            var total = ScanResult()
            for root in roots {
                let scanner = Scanner(index: index, excludedPaths: excluded[root] ?? [], minPhotoBytes: Scanner.iconSizeLimit)
                let r = (try? scanner.scan(root: URL(fileURLWithPath: root)) { p in
                    Task { @MainActor in self.activity = "Scanning \((p.root as NSString).lastPathComponent): \(p.filesSeen) files" }
                }) ?? ScanResult()
                total.added += r.added; total.changed += r.changed; total.unchanged += r.unchanged
                total.removed += r.removed; total.failed += r.failed; total.inCloud += r.inCloud
            }
            let summary = total
            await MainActor.run {
                self.activity = nil
                self.reloadFromIndex()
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

    func refreshQueueCounts() {
        queue.totalFiles = (try? index.count()) ?? 0
        queue.pendingFingerprints = (try? index.pendingFingerprintCount()) ?? 0
        queue.totalDocuments = (try? index.count(kind: .document)) ?? 0
        queue.pendingDocuments = ((try? index.pendingAnalysisCount()) ?? 0) + ((try? index.pendingPersonMatchCount()) ?? 0)
        queue.totalPhotos = (try? index.count(kind: .photo)) ?? 0
        queue.pendingFaces = faceEngine == nil ? 0 : ((try? FaceStore(index: index).pendingCount()) ?? 0)
        if let t = thumbnailMaker.remainingIfKnown() { queue.pendingThumbnails = t.total - t.done }
        queue.pendingScores = (try? ShotStore(index: index).pendingCount()) ?? 0
        queue.stacksPending = ShotStore(index: index).stacksNeedRebuild
        queue.pendingPlaces = config.lookUpPlaceNames ? ((try? PlaceStore(index: index).pendingCount()) ?? 0) : 0
        refreshSearchCounts(&queue)
    }

    private func refreshSearchCounts(_ q: inout QueueProgress) {
        q.pendingSearch = (try? SearchStore(index: index).pendingCount()) ?? q.pendingSearch
        q.pendingPhotoContent = (try? PhotoContentStore(index: index).pendingCount()) ?? q.pendingPhotoContent
        q.pendingDocumentText = (try? DocumentTextStore(index: index).pendingCount()) ?? q.pendingDocumentText
        q.pendingDates = (try? ImportantDateStore(index: index).pendingCount()) ?? q.pendingDates
    }

    /// Fingerprints queued files, then lets the AI read queued documents, in small batches at
    /// low priority. Progress is in the database, so it resumes after a restart. Waits while
    /// Low Power Mode is on; stops when paused or when the queue is empty.
    func startBackgroundWork() {
        refreshQueueCounts()
        guard config.isSetUp, queueTask == nil, !config.backgroundPaused, queue.hasWork else { return }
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
        let lookUpPlaces = config.lookUpPlaceNames
        let excluded = config.searchExcludedFolders
        var searchIndexer = SearchIndexer(store: SearchStore(index: index), excludedFolders: excluded,
                                          spotlight: SystemSpotlight.shared, spotlightEnabled: config.spotlightEnabled,
                                          thumbnails: ThumbnailCache.shared.store)
        searchIndexer.spotlightIncludesSensitive = config.spotlightIncludesSensitive
        let contentScanner = PhotoContentScanner(store: PhotoContentStore(index: index), analyzer: VisionPhotoContentAnalyzer(),
                                                 excludedFolders: excluded)
        let textScanner = DocumentTextScanner(store: DocumentTextStore(index: index), excludedFolders: excluded)
        queue.running = true
        queueTask = Task.detached(priority: .background) { [weak self] in
            let cancelled: @Sendable () -> Bool = { Task.isCancelled }
            var batches = 0
            while !Task.isCancelled {
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    await self?.queueStep(phase: nil, waiting: true, reloadPhotos: false)
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    continue
                }
                let fingerprinted = (try? Fingerprinter(index: index).fingerprintQueued(limit: 40, isCancelled: cancelled)) ?? 0
                if fingerprinted > 0 {
                    batches += 1
                    // Reloading the photo list is costly; do it now and then, and at the end.
                    await self?.queueStep(phase: .fingerprinting, waiting: false, reloadPhotos: batches % 25 == 0)
                    continue
                }
                // Documents and faces take turns, so neither waits days for the other.
                // Profiles are read each round so edits on the Family screen apply straight away.
                let organizer = DocumentOrganizer(classifier: classifier, topics: topics,
                                                  people: (try? index.profiles()) ?? [], peopleVersion: index.peopleVersion)
                var worked = false
                // Search entries are cheap (database only): new and moved files are findable by name
                // straight away, and gain their content as it is read below.
                if !Task.isCancelled, ((try? searchIndexer.step(limit: 300)) ?? 0) > 0 {
                    worked = true
                    await self?.queueStep(phase: .searchIndex, waiting: false, reloadPhotos: false)
                }
                // Thumbnails are quick and make the grid feel instant, so they get a bigger batch.
                if thumbnailMaker.remainingIfKnown() != nil, !Task.isCancelled, thumbnailMaker.step(limit: 24) > 0 {
                    worked = true
                    await self?.queueStep(phase: .thumbnails, waiting: false, reloadPhotos: false)
                }
                if ((try? index.pendingAnalysisCount()) ?? 0) + ((try? index.pendingPersonMatchCount()) ?? 0) > 0 {
                    await self?.queueStep(phase: .reading, waiting: false, reloadPhotos: false, force: true)
                    let read = (try? await organizer.analyzeQueued(index: index, limit: 4, libraryRoot: libraryRoot,
                                                                   isCancelled: cancelled)) ?? 0
                    if read > 0 { worked = true; await self?.queueStep(phase: .reading, waiting: false, reloadPhotos: false) }
                }
                if let faceScanner, !Task.isCancelled {
                    let n = (try? await faceScanner.step(limit: 16)) ?? 0
                    if n > 0 { worked = true; await self?.queueStep(phase: .faces, waiting: false, reloadPhotos: false) }
                }
                // Photo quality (similar shots, best photos), then video lengths.
                // The last step builds the stacks; show them straight away (not throttled).
                let buildsStacks = shotScanner.store.stacksNeedRebuild && ((try? shotScanner.store.pendingCount()) ?? 1) == 0
                if !Task.isCancelled, ((try? shotScanner.step(limit: 8)) ?? 0) > 0 {
                    worked = true
                    await self?.queueStep(phase: .scoring, waiting: false, reloadPhotos: false, force: buildsStacks)
                }
                if !Task.isCancelled, let vids = try? index.videosNeedingDuration(limit: 8), !vids.isEmpty {
                    for v in vids {
                        let seconds = try? await AVURLAsset(url: v.url).load(.duration).seconds
                        try? index.setDuration(seconds.flatMap { $0.isFinite ? $0 : nil }, for: v)
                    }
                    worked = true
                }
                // Full document text (with OCR for scans), then what is in each photo, for search.
                if !Task.isCancelled, ((try? textScanner.step(limit: 2, isCancelled: cancelled)) ?? 0) > 0 {
                    worked = true
                    await self?.queueStep(phase: .documentText, waiting: false, reloadPhotos: false)
                }
                // Important dates: quick (text already read), so a big batch.
                if !Task.isCancelled, ((try? ImportantDateStore(index: index).step(limit: 200)) ?? 0) > 0 {
                    worked = true
                    await self?.importantDatesChanged()
                }
                if !Task.isCancelled, ((try? contentScanner.step(limit: 4, isCancelled: cancelled)) ?? 0) > 0 {
                    worked = true
                    await self?.queueStep(phase: .photoContent, waiting: false, reloadPhotos: false)
                }
                // Place names, one area at a time and slowly (the geocoder is rate-limited).
                if lookUpPlaces, !Task.isCancelled, placeNamer.failures < 5, ((try? PlaceStore(index: index).pendingKeys(limit: 1)) ?? []).isEmpty == false {
                    if ((try? await placeNamer.step()) ?? 0) > 0 {
                        await self?.queueStep(phase: .places, waiting: false, reloadPhotos: false)
                    } else if !worked {
                        try? await Task.sleep(nanoseconds: 1_600_000_000)
                    }
                    worked = true
                }
                if worked { continue }
                break
            }
            await self?.queueStopped()
        }
    }

    private var lastQueueUpdate = Date.distantPast

    /// Updates progress at most about once a second, so the window is not redrawn for every batch.
    private func queueStep(phase: QueueProgress.Phase?, waiting: Bool, reloadPhotos: Bool, force: Bool = false) {
        let phaseChanged = (phase != nil && phase != queue.phase) || waiting != queue.waitingForLowPower
        guard force || phaseChanged || reloadPhotos || Date().timeIntervalSince(lastQueueUpdate) >= 1 else { return }
        lastQueueUpdate = Date()
        var q = queue
        q.phase = phase ?? q.phase
        q.waitingForLowPower = waiting
        q.totalFiles = (try? index.count()) ?? q.totalFiles
        q.pendingFingerprints = (try? index.pendingFingerprintCount()) ?? q.pendingFingerprints
        q.totalDocuments = (try? index.count(kind: .document)) ?? q.totalDocuments
        q.pendingDocuments = ((try? index.pendingAnalysisCount()) ?? 0) + ((try? index.pendingPersonMatchCount()) ?? 0)
        q.totalPhotos = (try? index.count(kind: .photo)) ?? q.totalPhotos
        q.pendingFaces = faceEngine == nil ? 0 : ((try? FaceStore(index: index).pendingCount()) ?? q.pendingFaces)
        if let t = thumbnailMaker.remainingIfKnown() { q.pendingThumbnails = t.total - t.done }
        if phase == .scoring || phase == .places || phaseChanged {
            q.pendingScores = (try? ShotStore(index: index).pendingCount()) ?? q.pendingScores
            q.stacksPending = ShotStore(index: index).stacksNeedRebuild
            q.pendingPlaces = config.lookUpPlaceNames ? ((try? PlaceStore(index: index).pendingCount()) ?? q.pendingPlaces) : 0
        }
        refreshSearchCounts(&q)
        if q != queue { queue = q }  // one change notification instead of four
        if phase == .reading && !force { reloadDocumentSuggestions() }
        if phase == .faces && (q.pendingFaces == 0 || faceGroups.isEmpty) { reloadFaces() }
        if (phase == .scoring && q.pendingScores == 0) || phase == .places { reloadPhotoExtras() }
        if reloadPhotos { photos = outsideReview((try? index.files(kind: .photo)) ?? photos) }
    }

    private func queueStopped() {
        queueTask = nil
        queue.running = false
        queue.phase = nil
        queue.waitingForLowPower = false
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
        let moves = PhotoOrganizer.plan(photos + videos, layout: config.photoLayout, libraryRoot: root, eventNames: config.eventNames,
                                        renameByDate: config.renamePhotosByDate)
        applyMoves(moves, title: "Organize photos and videos", label: "Organized photos and videos",
                   newRoot: config.organizeMode == .libraryFolder ? config.libraryPath : nil)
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
        let analyses = (try? index.analyses()) ?? [:]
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
                   newRoot: config.organizeMode == .libraryFolder ? config.libraryPath : nil) { [weak self] in
            self?.documentSuggestions.removeAll { movedIDs.contains($0.id) }
        }
    }

    // MARK: Moves and undo

    /// Shows the plan preview; nothing changes until the user confirms it.
    func applyMoves(_ moves: [PlannedMove], title: String = "Review changes", label: String,
                            newRoot: String? = nil, then: (() -> Void)? = nil) {
        // Live Photos, RAW+JPEG pairs and sidecars (.aae, .xmp) move and rename as one.
        let moves = AssetGroups.expand(moves)
        guard !moves.isEmpty else { lastMessage = "Nothing to change."; return }
        let summary = PlanSummary.make(moves, libraryRoot: config.libraryPath)
        pendingPlan = PendingPlan(title: title, summary: summary, moves: moves, label: label, newRoot: newRoot, then: then)
    }

    /// Applies the plan, or only `moves` when the user unticked some folders or files in the preview.
    func confirmPlan(_ plan: PendingPlan, moves chosen: [PlannedMove]? = nil) {
        pendingPlan = nil
        let moves = chosen ?? plan.moves, newRoot = plan.newRoot, then = plan.then
        let label = chosen == nil || chosen?.count == plan.moves.count ? plan.label : plan.label + " (\(moves.count) of \(plan.moves.count))"
        guard !moves.isEmpty else { lastMessage = "Nothing changed: every file was unticked."; return }
        activity = "Changing files…"
        let index = self.index
        Task.detached {
            let report = try? FileMover(index: index).apply(moves, newRoot: newRoot, label: label)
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
        let store = FaceStore(index: index)
        faceGroups = (try? store.groups()) ?? []
        peopleByPhoto = (try? store.peopleByPhoto(names: personNames)) ?? [:]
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
        let moves = CleanupScanner.libraryMoves(items, photoRoot: config.photoLibraryRoot, documentRoot: config.documentLibraryRoot)
        let moved = Set(moves.map(\.from))
        applyMoves(moves, title: "Sort into library", label: "Sorted \(moves.count) files into your library",
                   newRoot: config.organizeMode == .libraryFolder ? config.libraryPath : nil) { [weak self] in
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
        let engine = BackupEngine(index: index)
        backupStatus = config.backupFolder.flatMap { try? engine.status(roots: config.sourceRoots, destRoot: $0.path) }
        var extra: [String: BackupStatus] = [:]
        for p in config.extraBackupFolders { extra[p] = try? engine.status(roots: config.sourceRoots, destRoot: p) }
        extraBackupStatuses = extra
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

    func runBackup() {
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
        let excluded = roots.reduce(into: Set<String>()) { $0.formUnion(config.excludedPaths(whenScanning: $1)) }
            .union([LibraryConfig.supportDirectory.path])
        Task.detached(priority: .utility) {
            var total = BackupReport()
            var anyFailed = false
            for (n, dest) in dests.enumerated() {
                let where_ = dests.count > 1 ? " (\(n + 1) of \(dests.count))" : ""
                let report = try? BackupEngine(index: index).run(roots: roots, destRoot: dest, verifyFraction: verify, allFiles: allFiles,
                                                                 excludedPaths: excluded, versionPolicy: policy) { done, count, _ in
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
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.config.autoBackupWhenDriveConnected, !self.availableBackupPaths.isEmpty else { return }
                self.scanAll()
                // Give the scan a head start; runBackup waits if a scan is still running.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                while self.activity != nil { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                self.runBackup()
            }
        }
    }
}
