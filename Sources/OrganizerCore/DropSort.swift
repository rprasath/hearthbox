import Foundation

/// "Sort these": files and folders dropped on the window or the Dock icon, opened with Hearthbox
/// or sent from Finder's Services menu go into the library by the usual rules, after the plan preview.
public enum DropSort {
    /// The photos, videos and documents in `urls`: files as they are, folders walked (hidden
    /// files, apps and other packages skipped; a .pages document counts as one file).
    public static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        var seen = Set<String>()
        func add(_ u: URL) {
            let p = u.standardizedFileURL.path
            guard FileKind(fileExtension: u.pathExtension) != .other, seen.insert(p).inserted else { return }
            out.append(URL(fileURLWithPath: p))
        }
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue || DocumentPackages.isDocument(url) { add(url); continue }
            let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey]
            guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in walker {
                let v = try? u.resourceValues(forKeys: Set(keys))
                if v?.isDirectory == true {
                    if DocumentPackages.isDocument(u) { add(u); walker.skipDescendants() }
                    else if Scanner.skippedFolderNames.contains(u.lastPathComponent) { walker.skipDescendants() }
                    continue
                }
                if v?.isRegularFile == true { add(u) }
            }
        }
        return out
    }

    /// What the index would record for a file (size, dates, photo metadata), without indexing it.
    public static func describe(_ url: URL) -> IndexedFile? {
        let kind = FileKind(fileExtension: url.pathExtension)
        guard kind != .other else { return nil }
        let path = url.standardizedFileURL.path
        var size: Int64 = 0, modified = Date()
        if DocumentPackages.isDocument(url) {
            let s = DocumentPackages.stats(url); size = s.size; modified = s.modified
        } else if let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
            size = Int64(v.fileSize ?? 0); modified = v.contentModificationDate ?? modified
        }
        var f = IndexedFile(path: path, root: (path as NSString).deletingLastPathComponent, size: size, modified: modified,
                            sha256: "", kind: kind, inCloud: CloudFiles.isEvicted(path: path))
        if kind == .photo && !f.inCloud {
            let m = PhotoMetadata.read(from: url)
            f.captured = m.captured; f.pixelWidth = m.pixelWidth; f.pixelHeight = m.pixelHeight
            f.latitude = m.latitude; f.longitude = m.longitude; f.cameraModel = m.cameraModel
        }
        return f
    }

    /// Moves into the library: photos and videos by date (the library's layout), documents into
    /// their AI topic when it was read and is clear, else "Needs your call" (the AI suggests one
    /// later in To sort). Files already in place are left out.
    public static func plan(_ files: [IndexedFile], analyses: [String: DocumentAnalysis], photoRoot: String?, documentRoot: String?,
                            videoRoot: String? = nil,
                            layout: PhotoLayout, eventNames: [String: String] = [:], renameByDate: Bool = false,
                            calendar: Calendar = .current) -> [PlannedMove] {
        // Files already inside the library stay where they are (Organize does that job).
        let roots = [photoRoot, documentRoot, videoRoot].compactMap { $0 }.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let files = files.filter { f in !roots.contains { f.path.hasPrefix($0) } }
        var moves: [PlannedMove] = []
        if let photoRoot {
            let media = files.filter { $0.kind == .photo || $0.kind == .video }
            moves += PhotoOrganizer.plan(media, layout: layout, libraryRoot: photoRoot, videoRoot: videoRoot, eventNames: eventNames,
                                         renameByDate: renameByDate, calendar: calendar)
        }
        if let documentRoot {
            var taken = Set(moves.map(\.to))
            for f in files where f.kind == .document {
                var topic = Topics.needsYourCall
                if let a = analyses[f.path], abs(a.fileModified.timeIntervalSince(f.modified)) < 1,
                   a.suggestion.confidence >= DocumentOrganizer.confidenceThreshold, a.suggestion.topic != Topics.needsYourCall {
                    topic = a.suggestion.topic
                }
                let folder = (documentRoot as NSString).appendingPathComponent(FileNames.sanitizeFolder(topic))
                if (f.path as NSString).deletingLastPathComponent == folder { continue }
                let dest = FileMover.freePath((folder as NSString).appendingPathComponent(f.name), taken: taken)
                taken.insert(dest)
                moves.append(PlannedMove(from: f.path, to: dest))
            }
        }
        return moves.filter { $0.from != $0.to }
    }
}
