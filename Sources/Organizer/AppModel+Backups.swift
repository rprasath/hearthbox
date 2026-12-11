import AppKit
import OrganizerCore

/// Backup 1 and Backup 2 (1.4.0), replacing the backup drive, the second backup place and the
/// pool screens. Each copies the library into its drive's Photos, Videos and Documents folders.
extension AppModel {
    /// Once: the older backup settings become Backup 1 and 2. Nothing on the drives is touched;
    /// their copies are moved into the new folders (not copied again) by the first backup.
    func migrateBackupsOnce() {
        guard !config.backupsMigrated else { return }
        let members = (try? PoolStore.members(index: index)) ?? []
        let probe = SystemVolumeProbe()
        let (b1, b2) = BackupSets.migrate(backupFolder: config.backupFolder?.path, extraFolders: config.extraBackupFolders,
                                          poolMounts: members.map(\.mountPath),
                                          volumeRoot: { DiskSpace.volumeRoot($0) ?? Self.mountGuess($0) },
                                          physical: { probe.facts(for: $0)?.physicalID })
        config.backup1 = config.backup1 ?? b1
        config.backup2 = config.backup2 ?? b2
        config.backupsMigrated = true
        saveConfig()
    }

    /// "/Volumes/X" for a path on a drive that is not plugged in.
    nonisolated static func mountGuess(_ p: String) -> String? {
        let parts = p.split(separator: "/")
        return parts.count >= 2 && parts[0] == "Volumes" ? "/Volumes/" + parts[1] : nil
    }

    func backupTarget(_ slot: Int) -> BackupTarget? { slot == 1 ? config.backup1 : config.backup2 }

    func setBackupTarget(_ slot: Int, _ t: BackupTarget?) {
        if slot == 1 { config.backup1 = t } else { config.backup2 = t }
        saveConfig()
        refreshBackupTargets()
    }

    /// Choose a drive (or a folder on one) for Backup N: checked against the library's drive and
    /// the other backup, then its needs and free space are shown with Start.
    func chooseBackupDrive(_ slot: Int) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        panel.prompt = "Use for Backup \(slot)"
        panel.message = "Choose the drive for Backup \(slot). Hearthbox makes a \u{201C}\(BackupSets.folderName)\u{201D} folder on it with Photos, Videos and Documents."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.startAccessingSecurityScopedResource() { accessedURLs.append(url) }
        let path = url.standardizedFileURL.path
        guard let drive = DiskSpace.volumeRoot(path), drive != "/" || path.hasPrefix(homePath + "/") else { return }
        let probe = SystemVolumeProbe()
        let id = probe.facts(for: drive)?.physicalID
        let libraryPhysical = Set(config.libraryRoots.compactMap { probe.facts(for: LibraryBases.existingAncestor($0))?.physicalID })
        if let p = BackupSets.problem(physicalID: id, libraryPhysical: libraryPhysical, other: backupTarget(slot == 1 ? 2 : 1)) {
            lastMessage = p
            return
        }
        // A folder chosen on the drive is where the backup folder goes.
        var t = BackupTarget(drive: drive, physicalID: id)
        if path != drive {
            let base = (path as NSString).appendingPathComponent(BackupSets.folderName)
            t.photos = base + "/Photos"; t.videos = base + "/Videos"; t.documents = base + "/Documents"
        }
        setBackupTarget(slot, t)
    }

    /// Change one kind's folder (it can even be on another drive).
    func chooseBackupFolder(_ slot: Int, kind: LibraryBases.Kind) {
        guard var t = backupTarget(slot) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: LibraryBases.existingAncestor(t.folder(for: kind)))
        panel.prompt = "Use This Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let p = url.standardizedFileURL.path
        if config.isInLibrary(p) || config.libraryRoots.contains(where: { $0.hasPrefix(p + "/") }) {
            lastMessage = "A backup folder can't be inside the library, or hold it."
            return
        }
        switch kind {
        case .photos: t.photos = p
        case .videos: t.videos = p
        case .documents: t.documents = p
        }
        setBackupTarget(slot, t)
    }

    /// Needs, free space and what is done, for both backups, worked out in the background.
    func refreshBackupTargets() {
        let index = self.index, targets = [config.backup1, config.backup2]
        let pb = config.photoLibraryRoot, vb = config.videoLibraryRoot, db = config.documentLibraryRoot
        Task.detached(priority: .utility) {
            var out: [Int: BackupTargetInfo] = [:]
            for (i, t) in targets.enumerated() {
                guard let t else { continue }
                let s = try? BackupSets.status(index, t, photosBase: pb, videosBase: vb, documentsBase: db)
                out[i + 1] = BackupTargetInfo(status: s ?? BackupStatus(), free: t.isPluggedIn ? DiskSpace.free(t.photos) : nil)
            }
            let copies = (try? BackupSets.copies(index, targets: targets.compactMap { $0 })) ?? [:]
            await MainActor.run {
                self.backupTargetInfo = out
                self.backupCopyCounts = copies
            }
        }
    }

    /// Back up the library to Backup N (both when nil, each if plugged in).
    func runBackupTargets(_ only: Int? = nil) {
        let slots = [1, 2].filter { only == nil || $0 == only }.filter { backupTarget($0)?.isPluggedIn == true }
        guard !slots.isEmpty else {
            lastMessage = config.backupTargets.isEmpty ? "Choose a drive for Backup 1 first." : "Plug in the backup drive first."
            return
        }
        guard activity == nil, config.hasLibrary else { return }
        let index = self.index
        let pb = config.photoLibraryRoot, vb = config.videoLibraryRoot, db = config.documentLibraryRoot
        let verify = min(1, max(0.001, config.backupVerifyFraction))
        let policy = config.pruneVersions ? config.versionPolicy : nil
        let jobs = slots.compactMap { s in backupTarget(s).map { (s, $0, backupTarget(s == 1 ? 2 : 1)) } }
        activity = "Backing up…"
        activityProgress = 0
        let cancel = CancelFlag()
        backupCancel = cancel
        Task.detached(priority: .utility) {
            var lines: [String] = []
            var done: [(Int, Int)] = []
            for (slot, t, other) in jobs {
                if cancel.isSet { break }
                // Nothing in the library yet: nothing to copy, and the drive is left alone.
                if let st = try? BackupSets.status(index, t, photosBase: pb, videosBase: vb, documentsBase: db),
                   st.totalFiles == 0 { lines.append("Backup \(slot): the library is empty so far"); continue }
                let r = Result { try BackupSets.run(index, t, photosBase: pb, videosBase: vb, documentsBase: db,
                                                    others: other.map { [$0] } ?? [], verifyFraction: verify, versionPolicy: policy,
                                                    progress: { i, n, _ in
                    Task { @MainActor in
                        self.activity = "Backup \(slot) (\(t.name)): \(i.formatted()) of \(n.formatted())"
                        self.activityProgress = Double(i) / Double(max(n, 1))
                    }
                }, isCancelled: { cancel.isSet }) }
                switch r {
                case .success(let rep):
                    var s = "Backup \(slot): \(rep.copied.formatted()) copied"
                    if rep.relocated > 0 { s += ", \(rep.relocated.formatted()) moved from an older backup on the drive" }
                    if rep.verified > 0 { s += ", \(rep.verified.formatted()) checked" }
                    if !rep.failed.isEmpty { s += ", \(rep.failed.count.formatted()) failed" }
                    if rep.full { s += ". \(t.name) is full" }
                    lines.append(s)
                    done.append((slot, rep.copied + rep.relocated + rep.verified))
                case .failure(let e):
                    lines.append("Backup \(slot) stopped: " + (isDiskFullError(e) ? "\(t.name) is full." : e.localizedDescription))
                }
            }
            let summary = lines.joined(separator: ". ") + "."
            let finished = done
            await MainActor.run {
                self.activity = nil
                self.activityProgress = nil
                self.backupCancel = nil
                for (slot, n) in finished {
                    guard var t = self.backupTarget(slot) else { continue }
                    t.lastRun = Date()
                    t.lastVerifiedFiles = n
                    if slot == 1 { self.config.backup1 = t } else { self.config.backup2 = t }
                }
                self.saveConfig()
                self.lastMessage = summary
                self.refreshBackupTargets()
            }
        }
    }
}

struct BackupTargetInfo {
    var status: BackupStatus
    /// Nil when the drive is not plugged in.
    var free: Int64?
    var fits: Bool { status.pendingBytes == 0 || (free ?? 0) >= status.pendingBytes + DiskSpace.minimumFree }
}
