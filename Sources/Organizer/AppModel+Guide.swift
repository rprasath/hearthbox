import AppKit
import OrganizerCore

/// The guided setup (plan v2): 1 Choose, 2 Find, 3 Fingerprint, 4 Duplicates, 5 Organize,
/// 6 Back up, 7 Make searchable. Resumable: the step is saved in the settings.
enum GuideStep: Int, CaseIterable, Identifiable {
    case choose = 1, find, fingerprint, duplicates, organize, backUp, searchable
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .choose: return "Choose"
        case .find: return "Find"
        case .fingerprint: return "Fingerprint"
        case .duplicates: return "Duplicates"
        case .organize: return "Organize"
        case .backUp: return "Back up"
        case .searchable: return "Make searchable"
        }
    }
}

extension AppModel {
    var guideStep: GuideStep { GuideStep(rawValue: config.guideStep) ?? .choose }

    /// The guide shows instead of the main window until it is finished (or put off for now).
    var showGuide: Bool { !config.guideFinished && (!config.isSetUp || !guideLater) }

    func goToGuideStep(_ s: GuideStep) {
        config.guideStep = s.rawValue
        if s == .searchable { config.guideFinished = true }
        saveConfig()
        switch s {
        case .find: scanAll()
        case .fingerprint: startBackgroundWork()
        case .searchable: refreshProcessOnce { [weak self] in self?.startBackgroundWork() }
        case .duplicates: refreshFolderPairs()
        default: break
        }
        refreshFolderProgress()
    }

    /// Which copies step 7's work skips (every copy of a content but the library's), worked out in
    /// the background after each scan and before step 7 starts.
    func refreshProcessOnce(then: (@MainActor () -> Void)? = nil) {
        let index = self.index, roots = config.libraryRoots
        Task.detached(priority: .utility) {
            let n = (try? ProcessOnce.refresh(index, libraryRoots: roots)) ?? 0
            await MainActor.run {
                self.processOnceSkipped = n
                self.thumbnailMaker.reset()
                then?()
            }
        }
    }

    /// Step 1 done: folders and library chosen. The first listing starts.
    func finishChooseStep() {
        config.setupComplete = true
        goToGuideStep(.find)
    }

    // MARK: Per-folder progress (steps 2 and 3, and Home later)

    func refreshFolderProgress() {
        guard !countingFolders else { return }
        countingFolders = true
        let index = self.index, libraryRoots = config.libraryRoots
        let backupFolders = config.backupTargets.flatMap(\.folders)
        Task.detached(priority: .utility) {
            let p = (try? FolderProgress.all(index, libraryRoots: libraryRoots, backupFolders: backupFolders)) ?? [:]
            let week = try? WeeklySummary.make(index)
            await MainActor.run {
                if self.weekly != week { self.weekly = week }
                self.countingFolders = false
                let now = Date()
                let left = p.values.reduce(0) { $0 + $1.toFingerprint }
                self.fingerprintSamples.append((now, left))
                self.fingerprintSamples.removeAll { now.timeIntervalSince($0.0) > 120 }
                if self.folderProgress != p { self.folderProgress = p }
            }
        }
    }

    /// Files fingerprinted per second over the last two minutes (nil until it can tell).
    var fingerprintRate: Double? {
        guard let first = fingerprintSamples.first, let last = fingerprintSamples.last,
              last.0.timeIntervalSince(first.0) >= 10, first.1 > last.1 else { return nil }
        return Double(first.1 - last.1) / last.0.timeIntervalSince(first.0)
    }

    /// The chosen folders' progress, in the order they were chosen (a folder inside another is
    /// counted with the root it was scanned from).
    var chosenFolderProgress: [FolderProgress] {
        config.sourceRoots.map { folderProgress[$0] ?? FolderProgress(root: $0) }
    }

    // MARK: Duplicates by folder pair (step 4)

    func refreshFolderPairs() {
        guard !computingPairs else { return }
        computingPairs = true
        let index = self.index, libraryRoots = config.libraryRoots
        Task.detached(priority: .userInitiated) {
            let files = (try? index.files()) ?? []
            let probe = SystemVolumeProbe()
            var physicalOf: [String: String] = [:]
            func volumeRoot(_ p: String) -> String? {
                let parts = p.split(separator: "/")
                return parts.count >= 2 && parts[0] == "Volumes" ? "/Volumes/" + parts[1] : nil
            }
            func physical(_ p: String) -> String {
                guard let v = volumeRoot(p) else { return "mac" }
                if let c = physicalOf[v] { return c }
                let id = probe.facts(for: v)?.physicalID ?? v
                physicalOf[v] = id
                return id
            }
            let libraryPhysical = Set(libraryRoots.map(physical))
            let pairs = FolderPairs.pairs(files, libraryRoots: libraryRoots, physical: physical,
                                          isPreferredDrive: { volumeRoot($0) == nil || libraryPhysical.contains(physical($0)) })
            await MainActor.run {
                self.computingPairs = false
                self.folderPairs = pairs
            }
        }
    }

    /// Parks the extras of the accepted pairs in Review (with the usual preview, Undo in History).
    /// Extras on another physical drive stay where they are, as backup copies.
    func acceptPairs(_ pairs: [FolderPairs.Pair]) {
        guard let review = config.reviewRoot else {
            lastMessage = "Choose where the library lives first (step 1): Review sits next to it."
            return
        }
        let moves = FolderPairs.parkMoves(pairs, mainReview: review)
        let kept = pairs.reduce(0) { $0 + $1.backupCount }
        guard !moves.isEmpty else {
            lastMessage = "\(kept.formatted()) copies on other drives stay where they are and count as backup copies."
            folderPairs.removeAll { p in pairs.contains { $0.id == p.id } }
            return
        }
        let n = moves.count
        applyMoves(moves, title: "Park \(n.formatted()) duplicate\(n == 1 ? "" : "s") in Review",
                   label: "Parked \(n.formatted()) duplicate\(n == 1 ? "" : "s") in Review") { [weak self] in
            self?.refreshFolderPairs()
            self?.refreshFolderProgress()
        }
    }

    // MARK: New folders are scanned straight away

    /// A folder was added or ticked: scan soon (once, after the clicks settle), or right after
    /// the scan that is running now.
    func scanSoon() {
        guard config.setupComplete else { return }
        scanSoonTask?.cancel()
        scanSoonTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            if self.activity == nil { self.scanAll() } else { self.rescanAfterThis = true }
        }
    }
}

// MARK: Backup drive: choosing one shows what it needs and a Start button (1.3.0 quick fix)

struct BackupSpace: Equatable {
    let drive: String
    let needs: Int64
    let free: Int64
    var fits: Bool { free >= needs + DiskSpace.minimumFree }
}

extension AppModel {
    func backupDriveChosen() {
        guard let dest = config.backupFolder?.path else { return }
        let engine = BackupEngine(index: index), roots = config.sourceRoots
        let name = (dest as NSString).lastPathComponent
        Task.detached(priority: .userInitiated) {
            let needs = (try? engine.status(roots: roots, destRoot: dest))?.pendingBytes ?? 0
            let free = DiskSpace.free(dest) ?? 0
            await MainActor.run {
                let s = BackupSpace(drive: name, needs: needs, free: free)
                self.backupSpace = s
                let gb = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
                self.lastMessage = s.fits
                    ? "Backup drive set to \(name): needs \(gb(needs)), \(gb(free)) free. Open Backup and press Start Backup."
                    : "\(name) has \(gb(free)) free but the backup needs \(gb(needs)). Choose a bigger drive, or free space on it."
            }
        }
    }
}
