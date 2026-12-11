import AppKit
import OrganizerCore
import UniformTypeIdentifiers

/// Drag and drop, Open With and Finder's Services menu all end here.
extension AppModel {
    /// "Sort these": the plan preview for dropped or opened files and folders.
    func sortThese(_ urls: [URL]) {
        guard config.isSetUp else { lastMessage = "Finish setting up Hearthbox first, then drop files again."; return }
        guard config.photoLibraryRoot != nil || config.documentLibraryRoot != nil else {
            lastMessage = "Choose where your library lives first (Settings > General)."
            return
        }
        let index = self.index
        let photoRoot = config.photoLibraryRoot, documentRoot = config.documentLibraryRoot, videoRoot = config.videoLibraryRoot
        let layout = config.photoLayout, events = config.eventNames, rename = config.renamePhotosByDate
        let newRoots = libraryNewRoots
        activity = "Looking at \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items")…"
        Task.detached(priority: .userInitiated) {
            let found = DropSort.expand(urls)
            let files = found.compactMap { url in (try? index.file(at: url.standardizedFileURL.path)) ?? DropSort.describe(url) }
            let moves = DropSort.plan(files, analyses: (try? index.analyses()) ?? [:], photoRoot: photoRoot, documentRoot: documentRoot,
                                      videoRoot: videoRoot, layout: layout, eventNames: events, renameByDate: rename)
            let skipped = found.count - moves.count
            await MainActor.run {
                self.activity = nil
                NSApp.activate(ignoringOtherApps: true)
                guard !moves.isEmpty else {
                    self.lastMessage = found.isEmpty ? "No photos, videos or documents there." : "Those files are already in your library."
                    return
                }
                self.applyMoves(moves, title: "Sort these into your library",
                                label: "Sorted \(moves.count) dropped file\(moves.count == 1 ? "" : "s")", newRoots: newRoots)
                if skipped > 0 { self.lastMessage = "\(skipped) already in place or not a photo, video or document." }
            }
        }
    }

    /// Adds dropped photos to an album, when they are in the library.
    func addDropped(_ urls: [URL], toAlbum id: Int64) {
        let files = urls.compactMap { u -> IndexedFile? in
            let p = u.standardizedFileURL.path
            return file(p) ?? (try? index.file(at: p)) ?? nil
        }.filter { $0.kind == .photo || $0.kind == .video }
        guard !files.isEmpty else { lastMessage = "Only photos and videos in your library can go in an album."; return }
        addToAlbum(files, albumID: id)
    }
}

enum FileDrops {
    /// The file URLs in a drop.
    static func urls(from providers: [NSItemProvider]) async -> [URL] {
        var out: [URL] = []
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { c in
                _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u) }
            }
            if let url, url.isFileURL { out.append(url) }
        }
        return out
    }
}
