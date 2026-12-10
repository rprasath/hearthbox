import AppKit
import Foundation
import OrganizerCore

/// One search result with its file, ready to show.
struct SearchResult: Identifiable, Hashable {
    var id: String { file.path }
    let file: IndexedFile
    let snippet: String
    let score: Double
}

struct SearchResults: Equatable {
    var photos: [SearchResult] = []
    var documents: [SearchResult] = []
    var isEmpty: Bool { photos.isEmpty && documents.isEmpty }
}

extension AppModel {
    /// Runs a search off the main thread. Files in the Review folder are left out, as everywhere else.
    func runSearch(_ filters: SearchFilters) async -> SearchResults {
        let index = self.index
        let prefixes = config.reviewPrefixes
        return await Task.detached(priority: .userInitiated) { () -> SearchResults in
            let hits = (try? SearchStore(index: index).search(filters, limit: 600)) ?? []
            var out = SearchResults()
            for h in hits {
                if prefixes.contains(where: { h.path.hasPrefix($0) }) { continue }
                guard let f = try? index.file(at: h.path) else { continue }
                let r = SearchResult(file: f, snippet: h.snippet, score: h.score)
                if f.kind == .document { out.documents.append(r) } else { out.photos.append(r) }
            }
            return out
        }.value
    }

    /// Reads a plain-English question into filters (Apple Intelligence when available, else simple rules).
    func interpretQuestion(_ question: String) async -> SearchFilters {
        let context = QuestionContext(people: profiles.map(\.name), places: Array(Set(placeNames.values)).sorted(),
                                      topics: config.topics)
        return await NaturalQuery.interpret(question, engine: QuestionInterpreters.best(), context: context)
    }

    var questionEngineName: String { QuestionInterpreters.best()?.engineName ?? "simple rules" }

    var searchIndexedCount: Int { (try? SearchStore(index: index).count()) ?? 0 }

    /// Folders kept out of text and content reading. Text already read from them is dropped.
    func setSearchExclusions(_ folders: [String]) {
        let added = folders.filter { !config.searchExcludedFolders.contains($0) }
        config.searchExcludedFolders = folders
        saveConfig()
        let store = SearchStore(index: index)
        try? store.forgetContent(under: added)
        try? store.markAllDirty()
        restartBackgroundWork()
    }

    func addSearchExclusion() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Leave Out"
        panel.message = "Hearthbox won't read the text or contents of files in these folders. Their names and dates stay searchable."
        guard panel.runModal() == .OK else { return }
        let picked = panel.urls.map(\.path).filter { !config.searchExcludedFolders.contains($0) }
        if !picked.isEmpty { setSearchExclusions(config.searchExcludedFolders + picked) }
    }

    func setSpotlight(_ on: Bool) {
        config.spotlightEnabled = on
        saveConfig()
        if on { try? SpotlightSync.addEverything(store: SearchStore(index: index)) }
        restartBackgroundWork()
    }

    func setSpotlightIncludesSensitive(_ on: Bool) {
        config.spotlightIncludesSensitive = on
        saveConfig()
        try? SearchStore(index: index).markAllDirty()  // documents go in or come out of Spotlight
        restartBackgroundWork()
    }

    /// A Spotlight result was opened: show that file.
    func openFromSpotlight(_ path: String) {
        screen = .search
        searchOpenRequest = path
    }

    /// Settings that change what the queue does take effect straight away.
    func restartBackgroundWork() {
        guard let task = queueTask else { startBackgroundWork(); return }
        task.cancel()
        Task { @MainActor in
            for _ in 0..<50 where queueTask != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            startBackgroundWork()
        }
    }
}
