import AppKit
import OrganizerCore

extension AppModel {
    var homePath: String { FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path }

    /// Measures unique data vs copies per place, and the folders that are Safe to clear.
    func measureOneLibrary() {
        guard !measuring else { return }
        measuring = true
        let index = self.index, libraryRoots = config.libraryRoots, home = homePath
        let fill = config.pool.fillLimit
        let members = poolMembers.filter(\.counts)
        let engine = makePoolEngine()
        let targets = config.backupsMigrated ? config.backupTargets : nil
        Task.detached(priority: .userInitiated) {
            let files = (try? index.files()) ?? []
            let probe = SystemVolumeProbe()
            // Free space on each drive that holds a base, counted once per drive.
            var seen = Set<String>(), libraryFree: Int64 = 0
            for r in libraryRoots.isEmpty ? [home] : libraryRoots {
                guard let f = probe.facts(for: LibraryBases.existingAncestor(r)), seen.insert(f.volumeUUID).inserted else { continue }
                libraryFree += f.free
            }
            var poolUsable: Int64 = 0
            for m in members {
                guard let f = probe.facts(for: m.mountPath) else { continue }
                poolUsable += Int64(Double(f.capacity) * fill)
            }
            let measure = OneLibrary.measure(files, libraryRoots: libraryRoots, home: home, libraryFree: libraryFree, poolUsable: poolUsable)
            var safe: [OneLibrary.ClearCandidate] = []
            var adopted = 0
            if let targets, !libraryRoots.isEmpty {
                // Backup 1 and 2: an old copy can go once the library copy and both backups are checked.
                let backed = (try? BackupSets.copies(index, targets: targets)) ?? [:]
                let copies = OneLibrary.copiesOutside(poolCopies: backed, files: files, libraryRoots: libraryRoots)
                safe = OneLibrary.safeToClear(files, copies: copies, libraryRoots: libraryRoots, home: home, minCopies: 3)
            } else if !libraryRoots.isEmpty, let engine, let pool = try? engine.verifiedPoolCopies() {
                let copies = OneLibrary.copiesOutside(poolCopies: pool, files: files, libraryRoots: libraryRoots)
                // Files already on a pool drive count as its backup copies, so they are never cleared.
                let kept = (try? engine.adoptedCopies()) ?? []
                adopted = kept.count
                safe = OneLibrary.safeToClear(files, copies: copies, libraryRoots: libraryRoots, home: home,
                                              keep: Set(kept.map(\.path)))
            }
            await MainActor.run {
                self.adoptedCopyCount = adopted
                self.oneLibraryMeasure = measure
                self.safeToClear = safe
                self.measuring = false
            }
        }
    }

    /// The copies "Copy to the library" would make (all places, or one drive in the wizard), and
    /// what they take: worked out in the background (it reads the whole index and each file's size).
    func libraryCopyPlan(only placeKey: String? = nil) async -> (plan: [OneLibrary.PlannedCopy], preview: LibraryBases.Preview) {
        guard let photoRoot = config.photoLibraryRoot, let docRoot = config.documentLibraryRoot, let library = config.libraryRoots.first else {
            return ([], LibraryBases.Preview())
        }
        let index = self.index, videoRoot = config.videoLibraryRoot, roots = config.libraryRoots, layout = config.photoLayout
        let gap = config.eventGapHours, home = homePath, ctx = previewContext
        return await Task.detached(priority: .userInitiated) {
            let files = (try? index.files()) ?? []
            let volumes = OneLibrary.VolumeMatcher()
            let plan = OneLibrary.plan(files, libraryRoot: library, photoRoot: photoRoot, documentRoot: docRoot, videoRoot: videoRoot,
                                       libraryRoots: roots, layout: layout, eventGapHours: gap,
                                       analyses: AppModel.documentFolders(index: index), home: home, only: placeKey,
                                       sameVolume: volumes.same, keepNamedFolders: true)
            return (plan, AppModel.copyPreview(plan, ctx))
        }.value
    }

    /// Topic and family member of each analyzed document, for its library folder.
    nonisolated static func documentFolders(index: FileIndex) -> [String: (topic: String, person: String?)] {
        var out: [String: (topic: String, person: String?)] = [:]
        let rows = (try? index.db.query("SELECT a.path, a.topic, p.name FROM doc_analysis a LEFT JOIN people p ON p.id = a.person_id")) ?? []
        for r in rows { if let path = r.string("path"), let t = r.string("topic") { out[path] = (t, r.string("name")) } }
        return out
    }

    /// Copies into the library: copy only, each checked, one History batch (Undo trashes the copies).
    func copyToLibrary(_ plan: [OneLibrary.PlannedCopy]) {
        guard activity == nil, !plan.isEmpty, config.hasLibrary else { return }
        let index = self.index
        let n = plan.count
        let moves = plan.filter(\.move).map { PlannedMove(from: $0.from, to: $0.to) }
        let copies = plan.filter { !$0.move }
        let label = moves.isEmpty ? "Copied \(n.formatted()) file\(n == 1 ? "" : "s") to the library"
                                  : "Organized \(n.formatted()) file\(n == 1 ? "" : "s") into the library"
        let newRoots = libraryNewRoots
        activity = moves.isEmpty ? "Copying to the library…" : "Organizing into the library…"
        Task.detached(priority: .userInitiated) {
            // Files already on the library's drive are moved there (a rename: no space needed,
            // journaled, Undo puts them back); the rest are copied while there is room.
            let moved = moves.isEmpty ? nil : try? FileMover(index: index).apply(moves, newRoots: newRoots, label: label)
            var last = Date.distantPast
            let result = Result { try OneLibrary.copy(copies, index: index, label: label, progress: { i, total in
                guard Date().timeIntervalSince(last) >= 0.25 else { return }
                last = Date()
                Task { @MainActor in self.activity = "Copying to the library: \(i.formatted()) of \(total.formatted())" }
            }) }
            await MainActor.run {
                self.activity = nil
                switch result {
                case .success(let rep):
                    let failed = rep.failed.isEmpty ? "" : " \(rep.failed.count) could not be copied."
                    let stopped = rep.stopped.map { " Stopped: " + $0 + " The rest stay where they are." } ?? ""
                    let movedText = moved.map { m in "\(m.moved.formatted()) moved into the library on the same drive" + (m.skipped.isEmpty ? "" : " (\(m.skipped.count) could not be moved)") + "; " } ?? ""
                    self.lastMessage = movedText + "\(rep.copied.formatted()) files copied to the library (\(ByteCountFormatter.string(fromByteCount: rep.bytes, countStyle: .file))).\(failed)\(stopped) Copied originals are untouched; History can undo it."
                    if let m = moved, m.moved > 0 { self.lastUndoBatch = m.batch; self.reloadHistory() }
                case .failure(let e):
                    self.lastMessage = isDiskFullError(e) ? "Copying stopped: the disk with Hearthbox's index is full. Free some space, then try again."
                                                          : "Copying stopped: \(e.localizedDescription)"
                }
                // The new copies are indexed and then copied to the pool, after which their folders become Safe to clear.
                self.scanAll()
            }
        }
    }

    /// Moves the chosen Safe-to-clear folders to Review (kept there 30 days), with the usual preview.
    func clearToReview(_ candidates: [OneLibrary.ClearCandidate]) {
        guard let review = config.reviewRoot else { return }
        let moves = OneLibrary.clearMoves(candidates, reviewRoot: review)
        let n = moves.count
        applyMoves(moves, title: "Move to Review", label: "Moved \(n.formatted()) file\(n == 1 ? "" : "s") already in the library to Review") { [weak self] in
            self?.measureOneLibrary()
        }
    }

    func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use as Library"
        panel.message = "Choose (or create) the folder for your one library, on this Mac or a drive that stays connected"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setLibraryFolder(url.standardizedFileURL.path)
        measureOneLibrary()
    }

    /// One folder for everything: its Documents, Photos and Videos folders become the three bases.
    func setLibraryFolder(_ path: String) {
        config.libraryPath = path
        config.organizeMode = .libraryFolder
        config.documentsBase = (path as NSString).appendingPathComponent("Documents")
        config.photosBase = (path as NSString).appendingPathComponent("Photos")
        config.videosBase = (path as NSString).appendingPathComponent("Videos")
        saveConfig()
    }

    // MARK: Two Macs

    func setMacRole(_ role: MacRole?) {
        config.homeMac.role = role
        saveConfig()
        beat()
    }

    /// The shared Inbox: on the home Mac a folder it shares; on a companion that folder as mounted over File Sharing.
    func chooseInbox() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use as Inbox"
        panel.message = config.homeMac.role == .companion
            ? "Choose the home Mac's shared Inbox folder (in Finder's Network section)"
            : "Choose (or create) the Inbox folder you share with File Sharing"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.standardizedFileURL.path
        config.homeMac.inboxPath = path
        config.homeMac.inboxBookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        // On the home Mac, what arrives is filed by the Automations rules.
        if config.homeMac.role == .home, !config.inboxFolders.contains(path) { config.inboxFolders.append(path) }
        saveConfig()
        beat()
    }

    /// The Inbox folder if it is reachable now; a companion reconnects the share through its bookmark.
    var reachableInbox: String? {
        guard let path = config.homeMac.inboxPath else { return nil }
        if FileManager.default.fileExists(atPath: path) { return path }
        var stale = false
        if let data = config.homeMac.inboxBookmark,
           let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
           FileManager.default.fileExists(atPath: url.path) { return url.path }
        return nil
    }

    func openFileSharingSettings() {
        // Opens the pane only; turning File Sharing on stays the user's choice.
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    /// Companion: copies new photos, videos and documents to the home Mac's Inbox.
    func sendHomeNow() {
        guard config.homeMac.role == .companion, let inbox = reachableInbox, activity == nil else {
            if config.homeMac.role == .companion { lastMessage = "The home Mac's Inbox is not connected. Open it in Finder (Network) and try again." }
            return
        }
        let index = self.index, name = libraryName
        activity = "Sending new files to the home Mac…"
        Task.detached(priority: .utility) {
            let sent = (try? HomeInbox.sent(index: index)) ?? []
            let plan = HomeInbox.plan((try? index.files()) ?? [], inbox: inbox, macName: name, sent: sent)
            let n = plan.count
            let rep = n == 0 ? nil : try? HomeInbox.send(plan, index: index, label: "Sent \(n.formatted()) file\(n == 1 ? "" : "s") to the home Mac")
            await MainActor.run {
                self.activity = nil
                self.lastMessage = rep.map { "\($0.copied.formatted()) new files copied to the home Mac's Inbox. They stay on this Mac too." }
                    ?? "Nothing new to send: the home Mac has everything."
            }
        }
    }

    func sendHomeIfDue() {
        guard config.homeMac.role == .companion, !config.backgroundPaused, reachableInbox != nil else { return }
        sendHomeNow()
    }

    // MARK: Heartbeat

    var heartbeatFolders: [String] {
        guard config.homeMac.role != nil else { return [] }
        return [reachableInbox, Heartbeat.iCloudFolder()].compactMap { $0 }
    }

    /// Writes this Mac's heartbeat and reads the others' (every 2 minutes while a Mac role is set).
    func beat() {
        heartbeatTimer?.invalidate()
        guard config.homeMac.role != nil || config.homeMac.sharing else { otherMacs = []; return }
        let tick = { [weak self] in
            guard let self else { return }
            let folders = self.heartbeatFolders, me = MacID.current(), name = self.libraryName
            self.syncShared()
            Task.detached(priority: .utility) {
                Heartbeat.write(to: folders, mac: me, name: name)
                let others = Heartbeat.others(in: folders, me: me)
                await MainActor.run { self.otherMacs = others }
            }
        }
        tick()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in Task { @MainActor in tick() } }
    }
}
