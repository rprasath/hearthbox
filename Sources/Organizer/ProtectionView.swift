import AppKit
import OrganizerCore
import SwiftUI

extension AppModel {
    /// Records which drive each library and backup folder is on, then counts copies per file.
    func refreshProtection() {
        refreshDriveFacts()
        migrateBackupFoldersToPoolOnce()
        reloadPool()
        let index = self.index
        let sources = config.sourceRoots
        let library = config.libraryRoots
        let members = poolMembers
        let backups = config.backupPaths + members.filter { FileManager.default.fileExists(atPath: $0.lastRoot) }.map(\.lastRoot)
        let engine = makePoolEngine()
        let missingNoticeDue = Date().timeIntervalSince(lastPoolNotice) > 86400
        Task.detached(priority: .utility) {
            let probe = SystemVolumeProbe()
            try? DriveStore.refresh(index: index, sources: sources, libraryPaths: library, backups: Array(Set(backups)), probe: probe)
            // Drive health: SMART where the drive reports it.
            for m in members where FileManager.default.fileExists(atPath: m.lastRoot) && !m.physicalID.hasPrefix("cloud:") {
                if let smart = SystemVolumeProbe.smartStatus(mountPath: m.mountPath) {
                    try? index.db.execute("UPDATE pool_members SET smart=? WHERE drive_id=?", [smart, m.driveID])
                }
            }
            let drives = (try? DriveStore.all(index: index)) ?? []
            // Copies on drives being replaced or removed no longer count.
            var physical = (try? DriveStore.physicalByLocation(index: index)) ?? [:]
            for m in members where !m.counts { physical[m.lastRoot] = nil }
            let report = try? Protection.report(index: index, physical: physical)
            let status = try? engine?.status()
            await MainActor.run {
                self.drives = drives
                self.protection = report
                self.poolStatus = status
                self.queue.pendingPool = max(0, status?.waitingFiles ?? 0)
                self.reloadPool()
                if let s = status, missingNoticeDue, let n = Notices.poolDriveMissing(s.missingDrives, waiting: s.waitingForDrive) {
                    self.lastPoolNotice = Date()
                    self.post(n)
                }
                if (status?.waitingFiles ?? 0) > 0 { self.startBackgroundWork() }
            }
        }
    }

    func watchDrivesForProtection() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            driveObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let mounted = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.standardizedFileURL.path
                Task { @MainActor in
                    guard let self else { return }
                    self.refreshProtection()
                    // A pool drive was plugged in: catch up its copies (as a backup drive did before the pool).
                    if name == NSWorkspace.didMountNotification, self.config.autoBackupWhenDriveConnected,
                       let m = mounted, self.poolMembers.contains(where: { $0.lastRoot.hasPrefix(m + "/") || $0.mountPath == m }) {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        self.runPoolNow()
                    }
                }
            })
        }
    }
}

/// Safety & Setup > Protection: does every file have a second copy on another drive?
struct ProtectionView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if let r = model.protection, r.total > 0 {
                    groups(r)
                    ForeignPoolDrives()
                    PoolSection()
                    drives
                    if !r.oneCopyFolders.isEmpty { oneCopy(r) }
                } else {
                    PoolSection()
                    drives
                }
                HStack {
                    Button("Back Up Now") { model.poolMembers.isEmpty ? model.runBackup() : model.runPoolNow() }
                        .disabled(model.availableBackupPaths.isEmpty || model.activity != nil)
                    Button("Backup Details…") { model.screen = .backup }
                    SettingsButton(title: "Backup Settings…", tab: .backup)
                }
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .navigationTitle("Protection")
        .onAppear { model.refreshProtection() }
    }

    private var header: some View {
        let r = model.protection
        let ok = r?.allProtected == true
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .font(.system(size: 40)).foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(r?.headline ?? "Counting copies…").font(.title2.bold())
                Text("A file is protected when a copy of it is on a second drive: a backup drive, another disk, or iCloud Drive. Two folders on the same disk count as one.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let docs = model.baseInfo(.documents), docs.isICloud {
                    Text("Your Documents folder is in iCloud Drive, which counts as one copy; the backup pool keeps the second."
                         + (model.libraryCloudWaiting > 0 ? " \(model.libraryCloudWaiting.formatted()) library files are only in iCloud (Optimize Mac Storage): Hearthbox downloads them a few at a time to back them up\(model.config.pool.downloadLargeFromICloud ? "" : ", and photos or videos over \(Int(model.config.pool.iCloudMediaLimitMB)) MB wait until you allow it in Backup settings")." : ""))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let r, r.unknownBackupDrives > 0 {
                    Text("\(r.unknownBackupDrives.formatted()) files were backed up before Hearthbox knew which drive that was. Plug the backup drive in once so they count.")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
        }
    }

    private func groups(_ r: ProtectionReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("By kind").font(.headline)
            ForEach(ProtectionReport.Group.allCases, id: \.self) { g in
                if let t = r.groups[g], t.total > 0 {
                    HStack {
                        Text(g.label).frame(width: 130, alignment: .leading)
                        ProgressView(value: Double(t.total - t.oneCopy), total: Double(t.total))
                            .tint(t.oneCopy == 0 ? .green : .orange)
                        Text(t.oneCopy == 0 ? "All \(t.total.formatted()) have two copies"
                                            : "\(t.oneCopy.formatted()) of \(t.total.formatted()) have one copy")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 220, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var drives: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drives").font(.headline)
            if model.drives.isEmpty { Text("No drives recorded yet.").foregroundStyle(.secondary) }
            ForEach(model.drives) { d in DriveRow(drive: d) }
        }
    }

    private func oneCopy(_ r: ProtectionReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Folders with files that have one copy").font(.headline)
            ForEach(r.oneCopyFolders.prefix(20)) { f in
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text((f.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(f.files.formatted()) files · \(ByteCountFormatter.string(fromByteCount: f.bytes, countStyle: .file))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: f.path) } label: { Image(systemName: "arrow.right.circle") }
                        .buttonStyle(.borderless).help("Show in Finder")
                }
            }
            if r.oneCopyFolders.count > 20 {
                Text("and \(r.oneCopyFolders.count - 20) more folders").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct DriveRow: View {
    let drive: DriveRecord

    var body: some View {
        let mounted = drive.isMounted
        HStack(spacing: 10) {
            Image(systemName: drive.isCloud ? "icloud" : drive.isInternal ? "laptopcomputer" : "externaldrive")
                .foregroundStyle(mounted ? Color.secondary : Color.orange).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(drive.name).bold()
                    Text(roleLabel).font(.caption).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                    if !mounted {
                        Text("Not plugged in · last seen \(drive.lastSeen.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                if drive.capacity > 0 {
                    ProgressView(value: Double(drive.capacity - drive.free), total: Double(drive.capacity))
                        .tint(Double(drive.free) / Double(drive.capacity) < 0.1 ? .red : .accentColor)
                    Text("\(ByteCountFormatter.string(fromByteCount: drive.free, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: drive.capacity, countStyle: .file))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(mounted ? Color.secondary.opacity(0.06) : Color.orange.opacity(0.08)))
    }

    private var roleLabel: String {
        switch drive.role {
        case .library: return "Library"
        case .pool: return "Backup"
        case .source: return "Your files"
        case .other: return "Other"
        }
    }
}

/// The Protection line on Today.
struct ProtectionTodayLine: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let r = model.protection, r.total > 0 {
            Button { model.screen = .protection } label: {
                Label(r.headline, systemImage: r.allProtected ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .foregroundStyle(r.allProtected ? .green : .orange)
            }
            .buttonStyle(.plain)
            .help("Open Protection")
        }
    }
}

// MARK: Backup pool

extension AppModel {
    var libraryName: String { Host.current().localizedName ?? "My Mac" }

    /// The pool engine for the current library, or nil when the pool has no drives.
    func makePoolEngine() -> PoolEngine? {
        guard !poolMembers.isEmpty else { return nil }
        let physical = (try? DriveStore.physicalByLocation(index: index)) ?? [:]
        let roots = config.sourceRoots
        var rootPhysical: [String: String] = [:]
        for r in roots { rootPhysical[r] = physical[r] ?? "root:" + r }
        let memberRoots = Set(poolMembers.map(\.lastRoot))
        var e = PoolEngine(index: index, probe: SystemVolumeProbe(), roots: roots, rootPhysical: rootPhysical,
                           otherCopyPhysical: physical.filter { !memberRoots.contains($0.key) && !roots.contains($0.key) }, settings: config.pool)
        e.allFiles = config.backupAllFiles
        e.codeProjects = config.backupCodeProjects
        e.excludedPaths = roots.reduce(into: Set<String>()) { $0.formUnion(config.excludedPaths(whenScanning: $1)) }
            .union([LibraryConfig.supportDirectory.path])
        e.cloudFetch = libraryCloudFetch()
        return e
    }

    /// Once: the backup folders from before the pool become pool drives (their copies keep counting).
    func migrateBackupFoldersToPoolOnce() {
        let marker = LibraryConfig.supportDirectory.appendingPathComponent(".pool-migrated")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        let paths = config.backupPaths.filter { FileManager.default.fileExists(atPath: $0) }
        guard paths.count == config.backupPaths.count else { return }   // wait until every backup drive has been seen
        _ = try? PoolStore.migrateBackupFolders(paths, index: index, probe: SystemVolumeProbe())
        FileManager.default.createFile(atPath: marker.path, contents: Data())
    }

    func reloadPool() {
        poolMembers = (try? PoolStore.members(index: index)) ?? []
    }

    func poolStepped(_ r: PoolEngine.StepReport) {
        var s = r.status
        // The other-files counts come from the passes that walked the folders; keep the last ones.
        if s.otherFiles == 0, let old = poolStatus { s.otherFiles = old.otherFiles; s.otherFilesOneCopy = max(0, old.otherFilesOneCopy - r.otherCopied) }
        poolStatus = s
        libraryCloudWaiting = r.cloudWaiting
        queue.pendingPool = max(0, r.status.waitingFiles)
        if !r.drained.isEmpty {
            lastMessage = "\(r.drained.joined(separator: ", ")) left the pool: everything on it now has its copies on other drives."
            reloadPool()
        }
        if r.repaired > 0 { lastMessage = "Repaired \(r.repaired) damaged cop\(r.repaired == 1 ? "y" : "ies") in the pool from good copies." }
    }

    /// Drives that are plugged in now and not in the pool, with size and free space.
    var poolCandidates: [VolumeFacts] {
        let inPool = Set(poolMembers.map(\.driveID))
        let libraryPhysical = Set(drives.filter { $0.role == .library || $0.role == .source }.map(\.physicalID))
        return mountedDrives.filter { !inPool.contains($0.volumeUUID) && !libraryPhysical.contains($0.physicalID) }
    }

    var libraryPhysicalIDs: Set<String> { Set(drives.filter { $0.role == .library || $0.role == .source }.map(\.physicalID)) }

    func addPoolDrive(_ v: VolumeFacts) {
        do {
            try PoolStore.add(mountPath: v.mountPath, libraryName: libraryName, index: index, probe: SystemVolumeProbe(),
                              libraryPhysical: libraryPhysicalIDs)
            reloadPool()
            refreshProtection()
            startBackgroundWork()
        } catch PoolError.sameDiskAsLibrary {
            lastMessage = "\(v.name) is on the same disk as your library, so it would not be a second copy."
        } catch {
            lastMessage = "Could not add \(v.name): \(error.localizedDescription)"
        }
    }

    func removePoolDrive(_ m: PoolMember) {
        try? PoolStore.setState(m.driveID, .draining, index: index)
        lastMessage = "\(m.name) will leave the pool once everything on it has its copies on other drives."
        reloadPool(); refreshProtection(); startBackgroundWork()
    }

    func replacePoolDrive(_ m: PoolMember, with v: VolumeFacts) {
        do {
            try PoolStore.replace(m.driveID, with: v.mountPath, libraryName: libraryName, index: index, probe: SystemVolumeProbe(),
                                  libraryPhysical: libraryPhysicalIDs)
            lastMessage = "Rebuilding what was on \(m.name) onto \(v.name) from the other copies."
        } catch {
            lastMessage = "Could not use \(v.name): \(error.localizedDescription)"
        }
        reloadPool(); refreshProtection(); startBackgroundWork()
    }

    /// Back Up Now with a pool: run pool steps until nothing is left (with progress).
    func runPoolNow() {
        // Backup 1 and 2 replaced the pool.
        if config.backupsMigrated { runBackupTargets(); return }
        guard let engine = makePoolEngine(), activity == nil else { return }
        activity = "Copying to the backup pool…"
        Task.detached(priority: .utility) {
            var copied = 0, failed = 0
            var last = PoolEngine.StepReport()
            for _ in 0..<10_000 {
                guard let r = try? engine.step(limit: 200, verifyLimit: 200, otherFiles: true) else { break }
                last = r
                copied += r.copied; failed += r.failed.count
                let c = copied
                await MainActor.run { self.activity = "Copying to the backup pool: \(c.formatted()) copied" }
                if !r.didWork { break }
            }
            let final = last, total = copied, bad = failed
            await MainActor.run {
                self.activity = nil
                self.poolStepped(final)
                self.refreshBackupStatus()
                self.refreshProtection()
                self.post(Notices.backupFinished(copied: total, checked: final.verified, failed: bad))
            }
        }
    }
}

/// Pool drives of another Mac plugged in here: Hearthbox asks before writing to them.
struct ForeignPoolDrives: View {
    @EnvironmentObject var model: AppModel
    @State private var adding: VolumeFacts?

    var body: some View {
        ForEach(model.foreignPoolDrives, id: \.volume.volumeUUID) { d in
            HStack {
                Label("\(d.volume.name) is in the backup pool of \(model.macName(d.mac)). Hearthbox won't write to it here.", systemImage: "externaldrive.badge.questionmark")
                Spacer()
                Button("Use It on This Mac Too…") { adding = d.volume }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
        }
        .confirmationDialog("Add \(adding?.name ?? "") to this Mac's pool too?", isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } }),
                            titleVisibility: .visible, presenting: adding) { v in
            Button("Add to This Mac's Pool") { model.addPoolDrive(v); model.findForeignPoolDrives() }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Both Macs will put copies on it, each in its own folder. It counts as one drive for each.")
        }
    }
}

struct PoolSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Backup pool").font(.headline)
                Spacer()
                Menu("Add Drive") {
                    let c = model.poolCandidates
                    if c.isEmpty { Text("Plug in a drive to add it") }
                    ForEach(c, id: \.volumeUUID) { v in
                        Button("\(v.name): \(ByteCountFormatter.string(fromByteCount: v.free, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: v.capacity, countStyle: .file))") {
                            model.addPoolDrive(v)
                        }
                    }
                }
                .fixedSize()
            }
            Text("Hearthbox keeps each file on at least two different drives: your library is one, a pool drive the other. Family photos, home videos and family documents get a third copy when there is room. Folders stay together on one drive, in plain folders with a list (index.html) any Mac can open.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let s = model.poolStatus { statusLines(s) }
            if model.poolMembers.isEmpty {
                Text("No drives in the pool yet. Plug in an external drive and choose Add Drive.").foregroundStyle(.secondary)
            }
            ForEach(model.poolMembers) { m in PoolMemberRow(member: m) }
        }
    }

    @ViewBuilder private func statusLines(_ s: PoolStatus) -> some View {
        if s.otherFiles > 0 {
            Label(s.otherFilesOneCopy == 0 ? "Other files and code projects: all \(s.otherFiles.formatted()) have two copies"
                                           : "Other files and code projects: \(s.otherFilesOneCopy.formatted()) of \(s.otherFiles.formatted()) have one copy so far",
                  systemImage: "doc.on.doc")
                .foregroundStyle(s.otherFilesOneCopy == 0 ? Color.secondary : Color.orange)
        }
        if s.waitingFiles > 0 {
            Label("\(s.waitingFiles.formatted()) files (\(ByteCountFormatter.string(fromByteCount: s.waitingBytes, countStyle: .file))) are being copied", systemImage: "arrow.triangle.2.circlepath")
        }
        if s.waitingForDrive > 0 {
            Label("\(s.waitingForDrive.formatted()) files wait for \(ListFormatter.localizedString(byJoining: s.missingDrives)) to be plugged in", systemImage: "externaldrive.badge.exclamationmark")
                .foregroundStyle(.orange)
        }
        if s.shortFiles > 0 {
            Label("The pool needs \(ByteCountFormatter.string(fromByteCount: s.shortBytes, countStyle: .file)) more: \(s.shortFiles.formatted()) files have no room for a second copy\(s.precious > 0 ? " (\(s.precious.formatted()) of them family files)" : ""). Add a drive.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        }
    }
}

private struct PoolMemberRow: View {
    @EnvironmentObject var model: AppModel
    let member: PoolMember

    var body: some View {
        let drive = model.drives.first { $0.id == member.driveID }
        let mounted = drive?.isMounted ?? FileManager.default.fileExists(atPath: member.lastRoot)
        let lostDays = drive.map { Int(Date().timeIntervalSince($0.lastSeen) / 86400) } ?? 0
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: member.physicalID.hasPrefix("cloud:") ? "icloud" : "externaldrive").frame(width: 20)
                .foregroundStyle(member.isFailing ? .red : mounted ? .secondary : .orange)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(member.name).bold()
                    switch member.state {
                    case .active: EmptyView()
                    case .draining: Text("Leaving the pool").font(.caption).foregroundStyle(.secondary)
                    case .failed: Text("Replaced: rebuilding its copies").font(.caption).foregroundStyle(.secondary)
                    }
                    if member.isFailing {
                        Text(member.smart == "Failing" ? "Drive reports it is failing" : "\(member.readErrors) damaged copies found")
                            .font(.caption).foregroundStyle(.red)
                    } else if !mounted {
                        Text(lostDays >= Int(model.config.pool.lostAfterDays) ? "Not seen for \(lostDays) days: lost?" : "Not plugged in")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                if let d = drive, d.capacity > 0 {
                    ProgressView(value: Double(d.capacity - d.free), total: Double(d.capacity))
                        .tint(Double(d.capacity - d.free) / Double(d.capacity) > model.config.pool.rebalanceAt ? .orange : .accentColor)
                    Text("\(ByteCountFormatter.string(fromByteCount: d.free, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: d.capacity, countStyle: .file))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if member.state == .active {
                Menu("Replace") {
                    let c = model.poolCandidates
                    if c.isEmpty { Text("Plug in the new drive first") }
                    ForEach(c, id: \.volumeUUID) { v in Button("With \(v.name)") { model.replacePoolDrive(member, with: v) } }
                }
                .fixedSize()
                .help("Rebuild everything on this drive onto a new one, from the other copies")
                Button("Remove") { model.removePoolDrive(member) }
                    .help("Copies what is on it to the other drives first; it leaves the pool after that")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(member.isFailing ? Color.red.opacity(0.07) : mounted ? Color.secondary.opacity(0.06) : Color.orange.opacity(0.08)))
    }
}
