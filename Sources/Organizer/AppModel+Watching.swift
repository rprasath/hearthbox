import Foundation
import OrganizerCore

/// Folder watching: while the app runs, changes in the chosen folders reach the index within
/// seconds (no ⌘R needed). Paused together with the background work.
extension AppModel {
    /// Paths watched: the chosen folders, the library folder and the inbox folders.
    var watchedPaths: [String] {
        var paths = config.sourceRoots + config.inboxFolders
        paths = paths.filter { FileManager.default.fileExists(atPath: $0) }
        return Array(Set(paths)).sorted()
    }

    /// Starts (or restarts, after the folders changed) the watcher. Does nothing while paused.
    func startWatching() {
        guard config.isSetUp, config.watchFolders, !config.backgroundPaused else { stopWatching(); return }
        let paths = watchedPaths
        if let w = watcher, w.isRunning, w.paths == paths { return }
        let resumeFrom = watcher?.lastEventID ?? watchResumeID
        watcher?.stop()
        let w = FolderWatcher(paths: paths, latency: 5) { [weak self] events in
            Task { @MainActor in self?.handleWatchEvents(events) }
        }
        watcher = w
        let ok = w.start(since: resumeFrom)
        if ProcessInfo.processInfo.environment["HEARTHBOX_DEBUG_WATCH"] != nil { NSLog("watch start \(ok) \(paths)") }
        watchResumeID = nil
    }

    /// Stops watching; changes made meanwhile are picked up when it starts again.
    func stopWatching() {
        if let id = watcher?.lastEventID { watchResumeID = id }
        watcher?.stop()
        watcher = nil
    }

    func handleWatchEvents(_ events: [WatchEvent]) {
        if ProcessInfo.processInfo.environment["HEARTHBOX_DEBUG_WATCH"] != nil { NSLog("watch events \(events.map(\.path))") }
        let roots = config.sourceRoots
        var excluded = Set(config.reviewRoots)
        for b in config.backupPaths { excluded.insert(b) }
        excluded.insert(LibraryConfig.supportDirectory.path)
        let planner = FolderWatchPlanner(roots: roots, excluded: excluded)
        let actions = planner.actions(for: events)
        // Inbox folders are looked at for rules even when they are not chosen folders.
        let inboxes = config.inboxFolders.flatMap { [$0, FolderWatchPlanner.realPath($0)] }
        if events.contains(where: { e in inboxes.contains { e.path == $0 || e.path.hasPrefix($0 + "/") } }) {
            scheduleInboxCheck()
        }
        if ProcessInfo.processInfo.environment["HEARTHBOX_DEBUG_WATCH"] != nil { NSLog("watch actions \(actions) roots \(roots) activity \(activity ?? "-")") }
        guard !actions.isEmpty else { return }
        pendingWatchActions.append(contentsOf: actions)
        applyWatchActionsWhenIdle()
    }

    /// Runs queued watcher changes, one at a time and never during a full scan (which sees them anyway).
    func applyWatchActionsWhenIdle() {
        guard !watchUpdateRunning, !pendingWatchActions.isEmpty else { return }
        // A full scan is running: these wait for it to finish (scanAll calls back here).
        if activity?.hasPrefix("Scanning") ?? false { return }
        let actions = pendingWatchActions
        pendingWatchActions.removeAll()
        watchUpdateRunning = true
        let index = self.index
        let byRoot = Dictionary(grouping: actions, by: \.root)
        let explicit = config.explicitScanPaths
        let excluded = Dictionary(uniqueKeysWithValues: byRoot.keys.map { ($0, config.excludedPaths(whenScanning: $0)) })
        Task.detached(priority: .utility) {
            var total = ScanResult()
            for (root, list) in byRoot {
                var scanner = Scanner(index: index, excludedPaths: excluded[root] ?? [], minPhotoBytes: Scanner.iconSizeLimit)
                scanner.explicitPaths = explicit
                if let r = try? scanner.update(paths: list.map(\.path), root: URL(fileURLWithPath: root)) {
                    total.added += r.added; total.changed += r.changed; total.removed += r.removed
                }
            }
            let summary = total
            await MainActor.run {
                self.watchUpdateRunning = false
                if summary.added + summary.changed + summary.removed > 0 {
                    self.reloadFromIndex()
                    self.startBackgroundWork()
                    self.refreshThumbnailCache()
                }
                self.applyWatchActionsWhenIdle()
            }
        }
    }
}
