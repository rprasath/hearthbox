import AppKit
import Foundation
import OrganizerCore

/// Photos-app features: favourites, albums, similar shots, free up space, memories, places.
extension AppModel {
    /// Everything shown in the photo library (photos and videos).
    var library: [IndexedFile] { photos + videos }

    func reloadPhotoExtras() {
        let index = self.index
        Task.detached(priority: .userInitiated) {
            let e = PhotoExtras.load(index)
            await MainActor.run { self.apply(e) }
        }
    }

    func apply(_ e: PhotoExtras) {
        favourites = e.favourites
        shotScores = e.shotScores
        stacks = e.stacks
        stackOfPath = e.stackOfPath
        stackChoices = e.stackChoices
        familyMarks = e.familyMarks
        placeNames = e.placeNames
        albums = e.albums
        durations = e.durations
    }

    func placeName(_ f: IndexedFile) -> String? { PlaceStore.place(of: f, names: placeNames) }

    var utilityPaths: Set<String> { Set(shotScores.filter { $0.value.isUtility }.keys) }

    // MARK: Favourites and albums

    func setFavourite(_ on: Bool, _ files: [IndexedFile]) {
        try? index.setFavourite(on, paths: files.map(\.path))
        favourites = (try? index.favourites()) ?? favourites
    }

    func toggleFavourite(_ files: [IndexedFile]) {
        setFavourite(!files.allSatisfy { favourites.contains($0.path) }, files)
    }

    func addToAlbum(_ files: [IndexedFile], albumID: Int64?, newName: String? = nil) {
        var id = albumID
        if id == nil, let n = newName?.trimmingCharacters(in: .whitespaces), !n.isEmpty {
            id = try? index.createAlbum(n)
        }
        guard let id else { return }
        try? index.addToAlbum(id, paths: files.map(\.path))
        albums = (try? index.albums()) ?? albums
        lastMessage = "Added \(files.count) to \(albums.first { $0.id == id }?.name ?? "the album")."
    }

    func removeFromAlbum(_ files: [IndexedFile], albumID: Int64) {
        try? index.removeFromAlbum(albumID, paths: files.map(\.path))
        albums = (try? index.albums()) ?? albums
    }

    func deleteAlbum(_ id: Int64) {
        try? index.deleteAlbum(id)
        albums = (try? index.albums()) ?? albums
    }

    /// Moves files to the Review folder, after the plan preview. Nothing is deleted; Undo brings them back.
    func moveToReview(_ files: [IndexedFile], folder: String, title: String = "Move to Review", then: (() -> Void)? = nil) {
        guard let review = config.reviewRoot else { lastMessage = "Add a folder first."; return }
        applyMoves(ReviewMoves.plan(files, reviewRoot: review, folder: folder), title: title,
                   label: "Moved \(files.count) to the Review folder") { [weak self] in
            self?.reloadFromIndex()
            then?()
        }
    }

    // MARK: Similar shots

    func file(_ path: String) -> IndexedFile? { libraryByPath[path] }

    var libraryByPath: [String: IndexedFile] {
        Dictionary(library.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// One stack, ranked best first, with reasons.
    func rankedStack(_ id: String) -> [RankedShot] {
        guard let paths = stacks[id] else { return [] }
        let byPath = libraryByPath
        let shots = paths.compactMap { p in shotScores[p].map { ShotScore(path: p, analysis: $0) } }
        let pixels = Dictionary(paths.compactMap { p in byPath[p].map { (p, $0.pixelCount) } }, uniquingKeysWith: { a, _ in a })
        return ShotRanking.rank(shots, pixels: pixels, eyesClosedNames: eyesClosedNames(paths))
    }

    /// Names of the people whose eyes are closed, by matching the closed-eye faces to People.
    func eyesClosedNames(_ paths: [String]) -> [String: [String]] {
        guard faceEngine != nil else { return [:] }
        let names = personNames
        var faceGroupPerson: [String: Int64] = [:]
        for g in faceGroups { if let p = g.personID { for f in g.faces { faceGroupPerson[f.faceID] = p } } }
        let stored = ((try? FaceStore(index: index).faces()) ?? []).filter { paths.contains($0.path) }
        var out: [String: [String]] = [:]
        for path in paths {
            guard let closed = shotScores[path]?.eyesClosed, !closed.isEmpty else { continue }
            let faces = stored.filter { $0.path == path }
            out[path] = closed.map { rect in
                let match = faces.max { iou($0.bounds, rect) < iou($1.bounds, rect) }
                guard let m = match, iou(m.bounds, rect) > 0.3, let pid = faceGroupPerson[m.faceID], let n = names[pid] else { return "someone" }
                return n
            }
        }
        return out
    }

    private func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        let inter = i.width * i.height
        return inter / (a.width * a.height + b.width * b.height - inter)
    }

    func setKeep(_ keep: Bool, path: String) {
        try? ShotStore(index: index).setKeep(keep, path: path)
        stackChoices[path] = keep
    }

    /// Extras of a stack (not kept) go to Review.
    func applyStack(_ id: String) {
        let ranked = rankedStack(id)
        let keep = ShotRanking.kept(ranked, choices: stackChoices)
        let extras = ranked.filter { !keep.contains($0.path) }.compactMap { file($0.path) }
        guard !extras.isEmpty else { lastMessage = "Every shot in this stack is kept."; return }
        moveToReview(extras, folder: "Similar shots", title: "Similar shots")
    }

    /// Keeps the best (or ticked) shots of every stack; the rest go to Review.
    func keepBestInAllStacks() {
        var extras: [IndexedFile] = []
        for id in stacks.keys {
            let ranked = rankedStack(id)
            let keep = ShotRanking.kept(ranked, choices: stackChoices)
            extras += ranked.filter { !keep.contains($0.path) }.compactMap { file($0.path) }
        }
        guard !extras.isEmpty else { lastMessage = "No extra shots to move."; return }
        moveToReview(extras, folder: "Similar shots", title: "Keep the best in all stacks")
    }

    // MARK: Free up space

    func freeUpGroups() -> [FreeUpGroup] {
        let faces = faceEngine == nil ? [] : ((try? FaceStore(index: index).faces()) ?? [])
        return [
            FreeUpGroup(kind: .withoutFamily, files: FreeUpSpace.withoutFamily(photos, faces: faces, groups: faceGroups, marks: familyMarks)),
            FreeUpGroup(kind: .utility, files: FreeUpSpace.utility(photos, utilityPaths: utilityPaths)),
            FreeUpGroup(kind: .largeVideos, files: FreeUpSpace.largeVideos(videos))
        ]
    }

    func setFamily(_ on: Bool, group: FaceGroup) {
        try? FaceStore(index: index).setFamily(on, group: group)
        familyMarks = (try? FaceStore(index: index).familyMarks()) ?? familyMarks
    }

    // MARK: Memories

    func memoryAlbums(now: Date = Date()) -> [MemoryAlbum] {
        let score: (IndexedFile) -> Double? = { [shotScores] in shotScores[$0.path]?.aesthetics }
        var out: [MemoryAlbum] = []
        for child in profiles where Memories.isChild(child, now: now) {
            let paths = Set(faceGroups.filter { $0.personID == child.id }.flatMap(\.photoPaths))
            let theirs = photos.filter { paths.contains($0.path) }
            if let a = Memories.growingUp(child, photosOfChild: theirs, score: score, now: now) { out.append(a) }
        }
        out += Memories.trips(photos, gapHours: config.eventGapHours, placeName: { [placeNames] in PlaceStore.place(of: $0, names: placeNames) }).prefix(12)
        if let otd = Memories.onThisDay(library, now: now) { out.append(otd) }
        let years = Set(photos.map { Calendar.current.component(.year, from: $0.bestDate) }).sorted(by: >)
        for y in years.prefix(5) {
            if let b = Memories.bestOf(year: y, photos, scores: shotScores) { out.append(b) }
        }
        let byPath = libraryByPath
        out += albums.map { a in
            let items = a.paths.compactMap { byPath[$0] }
            return MemoryAlbum(id: "album-\(a.id)", kind: .user, title: a.name, subtitle: "\(items.count) items", items: items, albumID: a.id)
        }
        return out
    }

    /// Makes a timeline video in ~/Movies/Hearthbox, in the background with progress.
    func makeTimelineVideo(_ album: MemoryAlbum, length: Double, includeClips: Bool, music: URL?, captions: Bool) {
        guard videoTask == nil else { return }
        let items = album.items.map { (file: $0, caption: album.captions[$0.path] ?? Self.dateCaption($0)) }
        let plan = TimelinePlan.make(items, length: length, includeClips: includeClips)
        guard !plan.segments.isEmpty else { lastMessage = "This album has no photos to use."; return }
        var options = TimelineVideoMaker.Options()
        options.captions = captions
        options.music = music
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Hearthbox")
        let name = FileNames.sanitize("\(album.title) \(Self.stamp()).mp4")
        let out = movies.appendingPathComponent(name)
        let musicAccess = music?.startAccessingSecurityScopedResource() ?? false
        videoProgress = 0
        videoTask = Task.detached(priority: .utility) {
            do {
                try await TimelineVideoMaker(plan: plan, options: options).render(to: out, progress: { p in
                    Task { @MainActor in self.videoProgress = p }
                }, isCancelled: { Task.isCancelled })
                await MainActor.run {
                    self.lastMessage = "Made \(name) in Movies › Hearthbox."
                    NSWorkspace.shared.activateFileViewerSelecting([out])
                }
            } catch TimelineVideoMaker.Failure.cancelled {
                await MainActor.run { self.lastMessage = "Video canceled." }
            } catch {
                await MainActor.run { self.lastMessage = "Could not make the video: \(error.localizedDescription)" }
            }
            if musicAccess { music?.stopAccessingSecurityScopedResource() }
            await MainActor.run {
                self.videoProgress = nil
                self.videoTask = nil
            }
        }
    }

    func cancelTimelineVideo() { videoTask?.cancel() }

    static func dateCaption(_ f: IndexedFile) -> String {
        let df = DateFormatter()
        df.setLocalizedDateFormatFromTemplate("MMM yyyy")
        return df.string(from: f.bestDate)
    }

    static func stamp() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH.mm"
        return df.string(from: Date())
    }

    // MARK: Places

    func setLookUpPlaceNames(_ on: Bool) {
        config.lookUpPlaceNames = on
        saveConfig()
        refreshQueueCounts()
        if on { startBackgroundWork() }
    }
}

/// What the photo screens show besides the files, read together in the background.
struct PhotoExtras: @unchecked Sendable {
    var favourites: Set<String> = []
    var shotScores: [String: ShotAnalysis] = [:]
    var stacks: [String: [String]] = [:]
    var stackOfPath: [String: String] = [:]
    var stackChoices: [String: Bool] = [:]
    var familyMarks = FamilyMarks()
    var placeNames: [String: String] = [:]
    var albums: [FileIndex.Album] = []
    var durations: [String: Double] = [:]

    static func load(_ index: FileIndex) -> PhotoExtras {
        var e = PhotoExtras()
        e.favourites = (try? index.favourites()) ?? []
        e.shotScores = (try? ShotStore(index: index).scores(features: false)) ?? [:]
        e.stacks = (try? ShotStore(index: index).stacks()) ?? [:]
        for (id, paths) in e.stacks { for p in paths { e.stackOfPath[p] = id } }
        e.stackChoices = (try? ShotStore(index: index).keepChoices()) ?? [:]
        e.familyMarks = (try? FaceStore(index: index).familyMarks()) ?? FamilyMarks()
        e.placeNames = (try? PlaceStore(index: index).names()) ?? [:]
        e.albums = (try? index.albums()) ?? []
        e.durations = (try? index.durations()) ?? [:]
        return e
    }
}
