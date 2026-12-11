import XCTest
@testable import OrganizerCore

/// A pretend Photos library: never PhotoKit.
final class FakePhotos: PhotoLibraryWriting, @unchecked Sendable {
    var originals: [String: [String: Data]] = [:]   // id -> file name -> bytes
    var albums: [String: Set<String>] = [:]
    var deleted = Set<String>()
    var confirmDelete = true
    var created: [String] = []
    let lock = NSLock()

    func exportOriginals(_ id: String, to dir: URL) async throws -> [URL] {
        var out: [URL] = []
        for (name, data) in originals[id] ?? [:] {
            let u = dir.appendingPathComponent(name)
            try data.write(to: u)
            out.append(u)
        }
        return out
    }
    func info(_ id: String) -> ArchiveSidecar? {
        ArchiveSidecar(originalFilename: originals[id]?.keys.sorted().first ?? id, date: Date(timeIntervalSince1970: 1_600_000_000),
                       latitude: 1, longitude: 2, favorite: false, albums: ["Trip"], photosID: id)
    }
    func addToAlbum(_ ids: [String], named: String) async throws { lock.withLock { _ = albums[named, default: []].formUnion(ids) } }
    func delete(_ ids: [String]) async throws -> Bool {
        guard confirmDelete else { return false }
        lock.withLock { deleted.formUnion(ids) }; return true
    }
    func createVideo(from url: URL, like original: String) async throws -> String {
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        created.append(original); return "new-" + original
    }
}

final class ICloudReliefTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func days(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }

    func testCategories() {
        let assets: [ReliefAsset] = [
            ReliefAsset(id: "v-big-old", created: days(500), isVideo: true, size: 900_000_000, filename: "IMG_1.MOV"),
            ReliefAsset(id: "v-big-new", created: days(30), isVideo: true, size: 900_000_000, filename: "IMG_2.MOV"),
            ReliefAsset(id: "v-small-old", created: days(500), isVideo: true, size: 50_000_000, filename: "IMG_3.MOV"),
            ReliefAsset(id: "shot-old", created: days(200), size: 1_000, pixelWidth: 1170, pixelHeight: 2532, filename: "Screenshot.png", isScreenshot: true),
            ReliefAsset(id: "shot-new", created: days(10), size: 1_000, pixelWidth: 1170, pixelHeight: 2532, filename: "Screenshot 2.png", isScreenshot: true),
            ReliefAsset(id: "dup-big", created: days(100), size: 4_000, pixelWidth: 4000, pixelHeight: 3000, filename: "IMG_10.HEIC", hasLocation: true, perceptualHash: 0xFF00),
            ReliefAsset(id: "dup-small", created: days(90), size: 1_000, pixelWidth: 2000, pixelHeight: 1500, filename: "IMG_10 copy.JPG", hasLocation: true, perceptualHash: 0xFF01),
            ReliefAsset(id: "b1", created: days(50), size: 3_000, pixelWidth: 4000, pixelHeight: 3000, filename: "IMG_20.HEIC", burstID: "B", hasLocation: true,
                        analysis: ReliefAnalysis(faces: 2, familyFaces: 2, sharpness: 0.9)),
            ReliefAsset(id: "b2", created: days(50), size: 3_000, pixelWidth: 4000, pixelHeight: 3000, filename: "IMG_21.HEIC", burstID: "B", hasLocation: true,
                        analysis: ReliefAnalysis(faces: 2, familyFaces: 2, sharpness: 0.3, eyesClosed: 1)),
            ReliefAsset(id: "fav", created: days(50), size: 3_000, pixelWidth: 4000, pixelHeight: 3000, favorite: true, filename: "IMG_22.HEIC", burstID: "B", hasLocation: true),
            ReliefAsset(id: "wa", created: days(400), size: 200, pixelWidth: 1600, pixelHeight: 1200, filename: "IMG-20230101-WA0004.jpg"),
            ReliefAsset(id: "stranger", created: days(400), size: 2_000, pixelWidth: 4000, pixelHeight: 3000, filename: "IMG_30.HEIC", hasLocation: true,
                        perceptualHash: 0x1234_5678_9ABC, analysis: ReliefAnalysis(faces: 3, familyFaces: 0, sharpness: 0.5)),
            ReliefAsset(id: "receipt", created: days(20), size: 900, pixelWidth: 3000, pixelHeight: 4000, filename: "IMG_40.HEIC", hasLocation: true,
                        perceptualHash: 0xABCD_0000_0000, analysis: ReliefAnalysis(isDocument: true)),
        ]
        let c = ICloudRelief.candidates(assets, now: now)
        XCTAssertEqual(c[.largeOldVideos]?.map(\.id), ["v-big-old"])
        XCTAssertEqual(c[.screenshots]?.map(\.id), ["shot-old"])
        XCTAssertEqual(c[.duplicates]?.map(\.id), ["dup-small"])
        XCTAssertEqual(c[.duplicates]?.first?.keptID, "dup-big")
        XCTAssertEqual(c[.similarShots]?.map(\.id), ["b2"])        // sharpest b1 stays; the favorite too
        XCTAssertEqual(c[.similarShots]?.first?.keptID, "b1")
        XCTAssertEqual(c[.forwarded]?.map(\.id), ["wa"])
        XCTAssertEqual(c[.otherPeople]?.map(\.id), ["stranger"])
        XCTAssertEqual(c[.receipts]?.map(\.id), ["receipt"])
        // Each item in one category only.
        let all = c.values.flatMap { $0.map(\.id) }
        XCTAssertEqual(all.count, Set(all).count)
        XCTAssertEqual(ReliefCategory.allCases.filter(\.onByDefault), [.largeOldVideos, .similarShots, .screenshots, .duplicates])
        XCTAssertTrue(ReliefCategory.otherPeople.reviewOnly && ReliefCategory.forwarded.reviewOnly)
    }

    func testArchiveThenRemoveOnlyWithTwoVerifiedCopies() async throws {
        let t = TempDir()
        let index = try FileIndex.inMemory()
        let photos = FakePhotos()
        photos.originals["live"] = ["IMG_5.HEIC": Data("still".utf8), "IMG_5.MOV": Data("motion".utf8)]
        photos.originals["video"] = ["IMG_6.MOV": Data(repeating: 7, count: 5000)]
        let archive = ReliefArchive(index: index, libraryRoot: t.path + "/Library")
        let items = [ReliefAsset(id: "live", created: Date(timeIntervalSince1970: 1_600_000_000), size: 11, filename: "IMG_5.HEIC"),
                     ReliefAsset(id: "video", created: Date(timeIntervalSince1970: 1_500_000_000), isVideo: true, size: 5000, filename: "IMG_6.MOV")]
        // Too little room: nothing is exported.
        do { _ = try await archive.archive(items, access: photos, freeBytes: 100, reserve: 0); XCTFail() } catch ArchiveError.notEnoughSpace {}
        XCTAssertTrue(try archive.archived().isEmpty)
        let rep = try await archive.archive(items, access: photos, freeBytes: 1_000_000, reserve: 0)
        XCTAssertEqual(rep.archived, 2)
        let year2020 = t.path + "/Library/Archive from iCloud/2020"
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: year2020)), ["IMG_5.HEIC", "IMG_5.MOV", "IMG_5.json"])
        let sidecar = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: year2020 + "/IMG_5.json"))) as? [String: Any]
        XCTAssertEqual(sidecar?["albums"] as? [String], ["Trip"])
        XCTAssertEqual(sidecar?["photosID"] as? String, "live")

        // Library copy only: nothing can be removed.
        var r = try await archive.remove(["live", "video"], poolCopies: [:], access: photos, onlyAlbum: false)
        XCTAssertEqual(r.notSafe, ["live", "video"])
        XCTAssertTrue(photos.deleted.isEmpty && photos.albums.isEmpty)
        // The pool has the still but not the Live Photo's video yet: still not safe.
        let a = try archive.archived()
        let liveShas = a["live"]!.files
        let stillSha = liveShas.first { $0.key.hasSuffix(".HEIC") }!.value
        r = try await archive.remove(["live"], poolCopies: [stillSha: 1], access: photos, onlyAlbum: false)
        XCTAssertEqual(r.removed, 0)
        // Both files in the pool: album only (the default).
        var pool = Dictionary(uniqueKeysWithValues: liveShas.values.map { ($0, 1) })
        r = try await archive.remove(["live"], poolCopies: pool, access: photos, onlyAlbum: true)
        XCTAssertEqual(r.inAlbum, 1)
        XCTAssertEqual(photos.albums[ICloudRelief.albumName], ["live"])
        XCTAssertTrue(photos.deleted.isEmpty)
        // A damaged library copy makes it unsafe again.
        try Data("changed".utf8).write(to: URL(fileURLWithPath: year2020 + "/IMG_5.HEIC"))
        XCTAssertTrue(try archive.removable(["live"], poolCopies: pool).isEmpty)
        // The video: user cancels Apple's confirmation, then confirms.
        pool.merge(a["video"]!.files.values.map { ($0, 1) }, uniquingKeysWith: { a, _ in a })
        photos.confirmDelete = false
        r = try await archive.remove(["video"], poolCopies: pool, access: photos, onlyAlbum: false)
        XCTAssertTrue(r.cancelled)
        XCTAssertNil(try archive.archived()["video"]?.removedAt)
        photos.confirmDelete = true
        r = try await archive.remove(["video"], poolCopies: pool, access: photos, onlyAlbum: false)
        XCTAssertEqual(r.removed, 1)
        XCTAssertEqual(photos.deleted, ["video"])
    }

    /// Property: whatever happens, nothing is removed from Photos unless every archived file has
    /// its library copy (unchanged) and a pool copy.
    func testNoRemovalWithoutTwoVerifiedCopies() async throws {
        for _ in 0..<5 {
            let t = TempDir()
            let index = try FileIndex.inMemory()
            let photos = FakePhotos()
            var items: [ReliefAsset] = []
            for i in 0..<12 {
                photos.originals["a\(i)"] = ["IMG_\(i).HEIC": Data("p\(i)-\(UUID())".utf8)]
                items.append(ReliefAsset(id: "a\(i)", created: Date(), size: 40, filename: "IMG_\(i).HEIC"))
            }
            let archive = ReliefArchive(index: index, libraryRoot: t.path + "/L")
            let some = items.filter { _ in Bool.random() }
            _ = try await archive.archive(some, access: photos, freeBytes: 1 << 30, reserve: 0)
            var pool: [String: Int] = [:]
            for (_, a) in try archive.archived() {
                for (path, sha) in a.files {
                    if Bool.random() { pool[sha] = 1 }
                    if Int.random(in: 0..<5) == 0 { try FileManager.default.removeItem(atPath: path) }
                }
            }
            _ = try await archive.remove(items.map(\.id), poolCopies: pool, access: photos, onlyAlbum: false)
            let archived = try archive.archived()
            for id in photos.deleted {
                let a = try XCTUnwrap(archived[id])
                XCTAssertNotNil(a.removedAt)
                for (path, sha) in a.files {
                    XCTAssertEqual(pool[sha], 1, "removed without a pool copy")
                    XCTAssertTrue(FileManager.default.fileExists(atPath: path), "removed without its library copy")
                }
            }
            XCTAssertTrue(photos.deleted.isSubset(of: Set(some.map(\.id))))
        }
    }

    func testLighterCopyNeedsArchivedOriginal() async throws {
        let t = TempDir()
        let index = try FileIndex.inMemory()
        let photos = FakePhotos()
        photos.originals["v"] = ["IMG_9.MOV": Data(repeating: 1, count: 100)]
        let archive = ReliefArchive(index: index, libraryRoot: t.path + "/L")
        let transcode: (URL, URL) async throws -> Void = { src, dst in try FileManager.default.copyItem(at: src, to: dst) }
        var made = try await archive.lighterCopy("v", poolCopies: [:], access: photos, transcode: transcode)
        XCTAssertNil(made)
        _ = try await archive.archive([ReliefAsset(id: "v", created: Date(), isVideo: true, size: 100, filename: "IMG_9.MOV")],
                                      access: photos, freeBytes: 1 << 30, reserve: 0)
        let sha = try XCTUnwrap(try archive.archived()["v"]?.files.values.first)
        made = try await archive.lighterCopy("v", poolCopies: [sha: 1], access: photos, transcode: transcode)
        XCTAssertEqual(made, "new-v")
    }

    func testICloudDriveFilesTrashOnlyWithTwoCopiesAndUndo() throws {
        let t = TempDir()
        let index = try FileIndex.inMemory()
        let drive = t.path + "/CloudDocs"
        try FileManager.default.createDirectory(atPath: drive, withIntermediateDirectories: true)
        try Data("safe".utf8).write(to: URL(fileURLWithPath: drive + "/safe.pdf"))
        try Data("only".utf8).write(to: URL(fileURLWithPath: drive + "/only.pdf"))
        _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: drive))
        let files = try index.files()
        let safe = files.first { $0.name == "safe.pdf" }!, only = files.first { $0.name == "only.pdf" }!
        let copies = [safe.sha256: 2, only.sha256: 1]
        let c = ICloudRelief.candidates([], driveFiles: files, copiesOutside: copies)
        XCTAssertEqual(c[.driveInLibrary]?.map(\.name), ["safe.pdf"])
        let items = c[.driveInLibrary]! + [ReliefItem(id: only.path, category: .driveInLibrary, size: 4, date: nil, name: "only.pdf", isVideo: false, reason: "", keptID: nil)]
        let r = try ICloudDriveRelief.trash(items, files: files, copiesOutside: copies, index: index, label: "Moved 1 iCloud Drive file to the Trash")
        XCTAssertEqual(r.trashed, 1)
        XCTAssertEqual(r.notSafe, [only.path])
        XCTAssertFalse(FileManager.default.fileExists(atPath: safe.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: only.path))
        XCTAssertEqual(try FileMover(index: index).undo(batch: r.batch), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: safe.path))
    }
}

final class ReliefFactsTests: XCTestCase {
    func testFactsRoundTrip() throws {
        let index = try FileIndex.inMemory()
        let s = ReliefFactsStore(index: index)
        try s.setResource("a", size: 42, filename: "IMG_1.HEIC")
        try s.setAnalysis("a", ReliefAnalysis(faces: 2, familyFaces: nil, sharpness: 0.5, eyesClosed: 1, isDocument: true))
        try s.setAnalysis("b", ReliefAnalysis(faces: 1, familyFaces: 0))
        let all = try s.all()
        XCTAssertEqual(all["a"]?.size, 42)
        XCTAssertEqual(all["a"]?.filename, "IMG_1.HEIC")
        XCTAssertEqual(all["a"]?.analysis, ReliefAnalysis(faces: 2, familyFaces: nil, sharpness: 0.5, eyesClosed: 1, isDocument: true))
        XCTAssertEqual(all["b"]?.analysis?.familyFaces, 0)
        XCTAssertNil(all["b"]?.size)
    }
}

final class ReliefNoticeTests: XCTestCase {
    func testMonthlyNoticeAndTodayCard() {
        func item(_ c: ReliefCategory, _ size: Int64) -> ReliefItem {
            ReliefItem(id: UUID().uuidString, category: c, size: size, date: nil, name: "x", isVideo: c == .largeOldVideos, reason: "", keptID: nil)
        }
        XCTAssertNil(Notices.iCloudRelief([.largeOldVideos: [item(.largeOldVideos, 500_000_000)]]))
        // Review-only categories don't count toward the suggestion.
        XCTAssertNil(Notices.iCloudRelief([.otherPeople: [item(.otherPeople, 9_000_000_000)]]))
        let n = Notices.iCloudRelief([.largeOldVideos: [item(.largeOldVideos, 14_000_000_000)], .screenshots: [item(.screenshots, 1_000_000_000)]])
        XCTAssertEqual(n?.title, "14 GB of old videos are ready to archive")
        XCTAssertEqual(n?.target, .iCloudSpace)
        var i = TodayInputs()
        i.iCloudReliefBytes = 3_000_000_000
        XCTAssertEqual(TodayCards.cards(i).first { $0.kind == .iCloud }?.target, .iCloudSpace)
    }
}
