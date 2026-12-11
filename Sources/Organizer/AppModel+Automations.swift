import AppKit
import Foundation
import OrganizerCore

/// Automations: rules for new files in the inbox folders (Downloads, Desktop, ~/Hearthbox Inbox).
/// Suggest-mode matches wait in Automations (and on Today); Automatic rules file straight away
/// through the mover, as one History batch that Undo puts back.
extension AppModel {
    var todayInputs: TodayInputs {
        var i = TodayInputs()
        i.documentsToSort = documentSuggestions.count
        i.duplicateGroups = duplicateGroups.count
        i.duplicateBytes = duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes }
        i.similarStacks = stacks.count
        i.reviewCount = reviewItems.count
        i.reviewBytes = reviewItems.reduce(0) { $0 + $1.size }
        if config.backupsMigrated {
            // Backup 1 and 2: the Home table and backup line show them.
            i.backupConfigured = !config.backupTargets.isEmpty
            i.backupDriveConnected = config.backupTargets.contains(where: \.isPluggedIn)
            i.lastBackup = config.backupTargets.compactMap(\.lastRun).max()
            i.filesWaitingForBackup = backupTargetInfo.values.map(\.status.pendingFiles).max() ?? 0
        } else {
            i.backupConfigured = config.backupFolder != nil
            i.backupDriveConnected = backupDestination != nil
            i.lastBackup = backupStatus?.lastBackup
            i.filesWaitingForBackup = backupStatus?.pendingFiles ?? 0
        }
        i.cloudOnly = cloudOnlyCount
        i.inboxSuggestions = inboxSuggestions.count
        i.alreadyInPhotos = config.includeApplePhotos ? alreadyInPhotos.count : 0
        i.homeMacLine = homeMacLine
        i.libraryCloudOnly = libraryCloudWaiting
        i.mediaBaseInICloud = mediaBaseInICloud
        i.iCloudReliefBytes = ReliefCategory.allCases.filter(\.onByDefault).reduce(Int64(0)) { $0 + ICloudRelief.total(reliefItems[$1] ?? []) }
        return i
    }

    private static let dismissedKey = "dismissedInboxSuggestions"

    /// Suggestions the user skipped, by path and modified date (a changed file is suggested again).
    private var dismissedInbox: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue.suffix(2000)), forKey: Self.dismissedKey) }
    }

    private static func dismissKey(_ item: InboxItem) -> String { "\(item.path)|\(Int(item.modified.timeIntervalSince1970))" }

    /// Looks at the inbox folders a couple of seconds after a change (several changes, one look).
    func scheduleInboxCheck(after seconds: Double = 2) {
        inboxCheckTask?.cancel()
        inboxCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.checkInbox()
        }
    }

    /// Starts the hourly look (age rules such as "screenshots older than 14 days" need no file event).
    func startInboxTimer() {
        inboxTimer?.invalidate()
        inboxTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkInbox(); self?.sendHomeIfDue(); self?.monthlyReliefCheck() }
        }
        scheduleInboxCheck(after: 5)
    }

    /// Lists the inbox folders, applies the rules, files what Automatic rules matched and keeps
    /// the rest as suggestions.
    func checkInbox() {
        guard config.isSetUp else { return }
        let folders = config.inboxFolders.filter { FileManager.default.fileExists(atPath: $0) }
        let rules = config.inboxRules
        guard !folders.isEmpty, rules.contains(where: { $0.mode != .off }) else { inboxSuggestions = []; return }
        let index = self.index
        let documentRoot = config.documentLibraryRoot, reviewRoot = config.reviewRoot
        let wantsText = rules.contains { $0.mode != .off && !$0.textContains.isEmpty }
        let dismissed = dismissedInbox
        // While another Mac is working on the same folders, automatic rules only suggest.
        let paused = config.backgroundPaused || !otherMacs.isEmpty
        Task.detached(priority: .utility) {
            var items = InboxRules.list(folders: folders)
            let analyses = (try? index.analyses()) ?? [:]
            let texts = wantsText ? ((try? DocumentTextStore(index: index).stored(paths: items.map(\.path))) ?? [:]) : [:]
            for i in items.indices {
                if let a = analyses[items[i].path], abs(a.fileModified.timeIntervalSince(items[i].modified)) < 1 {
                    items[i].analysis = a.suggestion
                }
                if wantsText, FileKind(fileExtension: items[i].ext) == .document {
                    items[i].text = texts[items[i].path]?.text
                        ?? (items[i].size < 20_000_000 ? DocumentText.extract(from: URL(fileURLWithPath: items[i].path), limit: 20_000) : nil)
                }
            }
            let matches = InboxRules.evaluate(items, rules: rules, documentRoot: documentRoot, reviewRoot: reviewRoot)
            await MainActor.run {
                let automatic = paused ? [] : Array(matches.filter(\.automatic).prefix(500))
                self.inboxSuggestions = matches.filter { !$0.automatic && !dismissed.contains(Self.dismissKey($0.item)) }
                if !automatic.isEmpty { self.runAutomatic(automatic) }
            }
        }
    }

    /// Files what Automatic rules matched: one History batch, undoable, no preview.
    private func runAutomatic(_ matches: [InboxMatch]) {
        // Checked again right before moving: a file that changed in the meantime is left alone.
        let now = Date()
        let settled = matches.filter { m in
            let mod = (try? URL(fileURLWithPath: m.item.path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return mod.map { now.timeIntervalSince($0) >= InboxRules.settleSeconds } ?? false
        }
        // With other Macs: only folders this Mac looks after (the owner files the rest itself).
        let owners = config.homeMac.sharing ? sharedOwners : [:]
        let me = MacID.current()
        let ownedHere = settled.filter { FolderOwners.canChange($0.move.from, me: me, owners: owners) && FolderOwners.canChange($0.move.to, me: me, owners: owners) }
        guard !ownedHere.isEmpty else { return }
        let label = InboxRules.batchLabel(ownedHere, reviewRoot: config.reviewRoot)
        let newRoots = libraryNewRoots
        let index = self.index
        Task.detached(priority: .utility) {
            let report = try? FileMover(index: index).apply(ownedHere.map(\.move), newRoots: newRoots, label: label)
            await MainActor.run {
                guard let report, report.moved > 0 else { return }
                self.lastMessage = label + ". Safety & Setup > History can undo it."
                self.automationFiled(count: report.moved, label: label)
                self.reloadFromIndex()
            }
        }
    }

    /// Approves suggestions: the usual plan preview, then one batch.
    func approveInbox(_ matches: [InboxMatch]) {
        let moves = matches.map(\.move)
        let paths = Set(moves.map(\.from))
        let n = moves.count
        applyMoves(moves, title: "File new files", label: "Filed \(n) new file\(n == 1 ? "" : "s")",
                   newRoots: libraryNewRoots) { [weak self] in
            self?.inboxSuggestions.removeAll { paths.contains($0.item.path) }
        }
    }

    func dismissInbox(_ matches: [InboxMatch]) {
        var d = dismissedInbox
        for m in matches { d.insert(Self.dismissKey(m.item)) }
        dismissedInbox = d
        let paths = Set(matches.map(\.item.path))
        inboxSuggestions.removeAll { paths.contains($0.item.path) }
    }

    // MARK: Inbox folders and rules

    func addInboxFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Watch This Folder"
        panel.message = "New files that land in this folder are checked against your Automations rules."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addInboxFolder(url.standardizedFileURL.path)
    }

    func addInboxFolder(_ path: String) {
        guard !config.inboxFolders.contains(path) else { return }
        config.inboxFolders.append(path)
        saveConfig()
        startWatching()
        scheduleInboxCheck()
    }

    /// Creates ~/Hearthbox Inbox (a folder to drop things into) and watches it.
    func createHearthboxInbox() {
        let path = LibraryConfig.hearthboxInbox
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            addInboxFolder(path)
        } catch {
            lastMessage = "Could not create the inbox folder: \(error.localizedDescription)"
        }
    }

    func removeInboxFolder(_ path: String) {
        config.inboxFolders.removeAll { $0 == path }
        saveConfig()
        startWatching()
        scheduleInboxCheck()
    }

    func saveRule(_ rule: InboxRule) {
        if let i = config.inboxRules.firstIndex(where: { $0.id == rule.id }) {
            config.inboxRules[i] = rule
        } else {
            // The user's own rules go first, so they win over the built-in ones.
            let firstBuiltIn = config.inboxRules.firstIndex { $0.kind != .custom } ?? config.inboxRules.endIndex
            config.inboxRules.insert(rule, at: firstBuiltIn)
        }
        saveConfig()
        scheduleInboxCheck(after: 0.5)
    }

    func deleteRule(_ rule: InboxRule) {
        config.inboxRules.removeAll { $0.id == rule.id }
        saveConfig()
        scheduleInboxCheck(after: 0.5)
    }

    func setMode(_ mode: RuleMode, for rule: InboxRule) {
        var r = rule
        r.mode = mode
        saveRule(r)
    }
}
