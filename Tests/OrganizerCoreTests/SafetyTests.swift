import XCTest
@testable import OrganizerCore

/// Phase 1 safety: the move journal, History labels, and the other guards added with them.
final class MoveJournalTests: XCTestCase {
    struct Boom: Error {}

    private func indexed(_ t: TempDir, _ rel: String) throws -> (FileIndex, String) {
        let u = t.write(rel, "content of \(rel)")
        let index = try FileIndex.inMemory()
        try index.upsert(IndexedFile(path: u.standardizedFileURL.path, root: t.path, size: 10, modified: Date(),
                                     sha256: "abc", kind: .photo))
        return (index, u.standardizedFileURL.path)
    }

    func testMoveIsJournalledDoneAndLabelled() throws {
        let t = TempDir()
        let (index, src) = try indexed(t, "in/a.jpg")
        let dest = "\(t.path)/out/a.jpg"
        let mover = FileMover(index: index)
        let r = try mover.apply([PlannedMove(from: src, to: dest)], label: "Organized 1 photo")
        XCTAssertEqual(r.moved, 1)
        let rows = try index.db.query("SELECT status FROM moves WHERE batch=?", [r.batch])
        XCTAssertEqual(rows.map { $0.string("status") }, ["done"])
        let h = try mover.history()
        XCTAssertEqual(h.first?.label, "Organized 1 photo")
        XCTAssertEqual(h.first?.count, 1)
        XCTAssertEqual(h.first?.isUndone, false)
        XCTAssertEqual(try mover.originalPath(of: dest), src)

        try mover.undo(batch: r.batch)
        XCTAssertEqual(try mover.history().first?.isUndone, true)
        XCTAssertTrue(try mover.recentBatches().isEmpty)
    }

    func testFailureAfterMoveLeavesPendingRowThatReconcileFinishes() throws {
        let t = TempDir()
        let (index, src) = try indexed(t, "in/a.jpg")
        let dest = "\(t.path)/out/a.jpg"
        var mover = FileMover(index: index)
        mover.afterFileMoved = { _ in throw Boom() }
        let r = try mover.apply([PlannedMove(from: src, to: dest)], label: "Organized")
        // The file moved but the index never heard about it.
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest))
        XCTAssertNotNil(try index.file(at: src))
        XCTAssertEqual(try index.db.query("SELECT status FROM moves").first?.string("status"), "pending")
        // A pending move is not offered for undo yet.
        XCTAssertEqual(try FileMover(index: index).undo(batch: r.batch), 0)

        // Next launch.
        XCTAssertEqual(try FileMover(index: index).reconcile(), 1)
        XCTAssertNil(try index.file(at: src))
        XCTAssertNotNil(try index.file(at: dest))
        XCTAssertEqual(try index.db.query("SELECT status FROM moves").first?.string("status"), "done")
        // And now Undo brings it back.
        XCTAssertEqual(try FileMover(index: index).undo(batch: r.batch), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: src))
    }

    func testReconcileDropsMovesThatNeverHappened() throws {
        let t = TempDir()
        let (index, src) = try indexed(t, "in/a.jpg")
        // A crash right after the journal row was written, before the file moved.
        try index.db.execute("INSERT INTO moves (batch, from_path, to_path, at, status) VALUES ('b', ?, ?, ?, 'pending')",
                             [src, "\(t.path)/out/a.jpg", Date()])
        XCTAssertEqual(try FileMover(index: index).reconcile(), 1)
        XCTAssertEqual(try index.db.query("SELECT COUNT(*) AS n FROM moves").first?.int("n"), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: src))
        XCTAssertNotNil(try index.file(at: src))
    }

    func testOldJournalRowsCountAsDoneAfterMigration() throws {
        let t = TempDir()
        let path = "\(t.path)/index.sqlite"
        do {
            // A version-5 style database: moves without status.
            let db = try SQLiteDatabase(path: path)
            try db.execute("""
                CREATE TABLE moves (id INTEGER PRIMARY KEY AUTOINCREMENT, batch TEXT NOT NULL, from_path TEXT NOT NULL,
                to_path TEXT NOT NULL, at REAL NOT NULL, undone INTEGER NOT NULL DEFAULT 0)
                """)
            try db.execute("INSERT INTO moves (batch, from_path, to_path, at) VALUES ('old', '/a', '/b', 0)")
        }
        let index = try FileIndex(path: path)
        XCTAssertEqual(index.schemaVersion, FileIndex.currentSchemaVersion)
        let h = try FileMover(index: index).history()
        XCTAssertEqual(h.count, 1)
        XCTAssertTrue(h[0].label.hasPrefix("Changed 1 files on"))
        XCTAssertFalse(h[0].isUndone)
    }

    func testBatchThatChangedNothingIsNotListed() throws {
        let index = try FileIndex.inMemory()
        let r = try FileMover(index: index).apply([PlannedMove(from: "/nope/a.jpg", to: "/nope/b.jpg")], label: "Nothing")
        XCTAssertEqual(r.skipped.count, 1)
        XCTAssertTrue(try FileMover(index: index).history().isEmpty)
    }
}

final class CloudFileTests: XCTestCase {
    func testDecision() {
        XCTAssertTrue(CloudFiles.isEvicted(flags: CloudFiles.datalessFlag, isUbiquitous: nil, downloadingStatus: nil))
        XCTAssertTrue(CloudFiles.isEvicted(flags: CloudFiles.datalessFlag | 0x8000, isUbiquitous: false, downloadingStatus: nil))
        XCTAssertFalse(CloudFiles.isEvicted(flags: 0, isUbiquitous: nil, downloadingStatus: nil))
        XCTAssertFalse(CloudFiles.isEvicted(flags: nil, isUbiquitous: nil, downloadingStatus: nil))
        XCTAssertTrue(CloudFiles.isEvicted(flags: 0, isUbiquitous: true, downloadingStatus: .notDownloaded))
        // An older version on the Mac still has content to read.
        XCTAssertFalse(CloudFiles.isEvicted(flags: 0, isUbiquitous: true, downloadingStatus: .downloaded))
        XCTAssertFalse(CloudFiles.isEvicted(flags: 0, isUbiquitous: true, downloadingStatus: .current))
        // Not an iCloud item: its status means nothing.
        XCTAssertFalse(CloudFiles.isEvicted(flags: 0, isUbiquitous: false, downloadingStatus: .notDownloaded))
    }

    func testOrdinaryFileIsLocal() {
        let t = TempDir()
        let u = t.write("a.txt", "here")
        XCTAssertFalse(CloudFiles.isEvicted(path: u.path))
        XCTAssertFalse(CloudFiles.isEvictedNow(u))
    }

    func testCloudFilesAreNeverReadComparedOrBackedUp() throws {
        let t = TempDir()
        let a = t.write("Photos/a.jpg", "same bytes").standardizedFileURL.path
        let b = t.write("Photos/b.jpg", "same bytes").standardizedFileURL.path
        let index = try FileIndex.inMemory()
        try index.upsert(IndexedFile(path: a, root: t.path, size: 10, modified: Date(), sha256: "", kind: .photo))
        try index.upsert(IndexedFile(path: b, root: t.path, size: 10, modified: Date(), sha256: "", kind: .photo, inCloud: true))
        XCTAssertEqual(try index.cloudCount(), 1)
        XCTAssertEqual(try index.file(at: b)?.inCloud, true)

        try Fingerprinter(index: index).fingerprintAll()
        XCTAssertEqual(try index.pendingFingerprintCount(), 0, "the cloud file leaves the queue")
        XCTAssertFalse(try index.file(at: a)!.sha256.isEmpty)
        XCTAssertTrue(try index.file(at: b)!.sha256.isEmpty, "never read")

        // Even with a fingerprint from before it was evicted, it is not called a duplicate.
        try index.setFingerprint(path: b, sha256: try index.file(at: a)!.sha256, perceptualHash: nil)
        XCTAssertTrue(DuplicateFinder().findAllGroups(in: try index.files()).isEmpty)

        // Other queues leave it alone.
        XCTAssertEqual(try PhotoContentStore(index: index).pending(limit: 10).map(\.path), [a])
        XCTAssertEqual(try ShotStore(index: index).photosNeedingScores(limit: 10).map(\.path), [a])

        let dest = "\(t.path)/Backup"
        let report = try BackupEngine(index: index).run(roots: [t.path], destRoot: dest)
        XCTAssertEqual(report.copied, 1)
        XCTAssertEqual(report.inCloud, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(dest)/\((t.path as NSString).lastPathComponent)/Photos/b.jpg"))
        XCTAssertEqual(try BackupEngine(index: index).status(roots: [t.path], destRoot: dest).inCloud, 1)
    }
}

final class AssetGroupTests: XCTestCase {
    func testStemsAndRoles() {
        XCTAssertEqual(AssetGroups.stem(of: "IMG_1.HEIC.xmp"), "IMG_1.HEIC".dropLast(5).description)
        XCTAssertEqual(AssetGroups.stem(of: "IMG_1.AAE"), "IMG_1")
        XCTAssertEqual(AssetGroups.stem(of: "notes.v2.xmp"), "notes.v2")
        XCTAssertTrue(AssetGroups.formsGroup(["IMG_1.HEIC", "IMG_1.MOV"]))
        XCTAssertTrue(AssetGroups.formsGroup(["DSC_1.NEF", "DSC_1.JPG"]))
        XCTAssertTrue(AssetGroups.formsGroup(["IMG_1.JPG", "IMG_1.AAE"]))
        XCTAssertFalse(AssetGroups.formsGroup(["IMG_1.JPG", "IMG_1.HEIC"]), "two plain images are not a pair")
        XCTAssertFalse(AssetGroups.formsGroup(["clip.MOV", "clip.xmp"]), "no image")
        XCTAssertEqual(AssetGroups.primary(of: ["/a/IMG_1.MOV", "/a/IMG_1.HEIC", "/a/IMG_1.AAE"]), "/a/IMG_1.HEIC")
        XCTAssertEqual(AssetGroups.primary(of: ["/a/D.NEF", "/a/D.JPG"]), "/a/D.JPG")
    }

    func testLivePhotoAndSidecarFollowThePrimarysNewNameAndFolder() throws {
        let t = TempDir()
        for n in ["IMG_1.HEIC", "IMG_1.MOV", "IMG_1.AAE", "IMG_2.JPG"] { t.write("in/\(n)", n) }
        let src = "\(t.path)/in"
        let moves = [
            PlannedMove(from: "\(src)/IMG_1.HEIC", to: "\(t.path)/lib/2024/2024-01/2024-01-01 10.00.00.heic"),
            // The movie was planned on its own, by its file date, somewhere else.
            PlannedMove(from: "\(src)/IMG_1.MOV", to: "\(t.path)/lib/2025/2025-03/IMG_1.MOV"),
            PlannedMove(from: "\(src)/IMG_2.JPG", to: "\(t.path)/lib/2024/2024-01/IMG_2.JPG"),
        ]
        let out = AssetGroups.expand(moves)
        let to = Dictionary(uniqueKeysWithValues: out.map { ($0.from, $0.to) })
        XCTAssertEqual(out.count, 4)
        XCTAssertEqual(to["\(src)/IMG_1.HEIC"], "\(t.path)/lib/2024/2024-01/2024-01-01 10.00.00.heic")
        XCTAssertEqual(to["\(src)/IMG_1.MOV"], "\(t.path)/lib/2024/2024-01/2024-01-01 10.00.00.MOV")
        XCTAssertEqual(to["\(src)/IMG_1.AAE"], "\(t.path)/lib/2024/2024-01/2024-01-01 10.00.00.AAE")
        XCTAssertEqual(to["\(src)/IMG_2.JPG"], "\(t.path)/lib/2024/2024-01/IMG_2.JPG")

        // Applying it moves all three together, and Undo brings all three back.
        let index = try FileIndex.inMemory()
        let r = try FileMover(index: index).apply(out, label: "Organized")
        XCTAssertEqual(r.moved, 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(t.path)/lib/2024/2024-01/2024-01-01 10.00.00.MOV"))
        try FileMover(index: index).undo(batch: r.batch)
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(src)/IMG_1.MOV"))
    }

    func testRawJpegPairTakesTheSameFreeNameWhenOneIsTaken() throws {
        let t = TempDir()
        t.write("in/DSC_1.NEF", "raw")
        t.write("in/DSC_1.JPG", "jpg")
        t.write("in/DSC_1.NEF.xmp", "xmp")
        // Only the RAW's name is taken at the destination.
        t.write("out/DSC_1.NEF", "someone else's raw")
        let out = AssetGroups.expand([PlannedMove(from: "\(t.path)/in/DSC_1.JPG", to: "\(t.path)/out/DSC_1.JPG")])
        XCTAssertEqual(Set(out.map(\.to)), ["\(t.path)/out/DSC_1 (2).JPG", "\(t.path)/out/DSC_1 (2).NEF", "\(t.path)/out/DSC_1 (2).NEF.xmp"])
    }

    func testCompanionsStayWhenThePrimaryStays() throws {
        let t = TempDir()
        t.write("lib/IMG_1.HEIC", "h")
        t.write("lib/IMG_1.MOV", "m")
        let out = AssetGroups.expand([PlannedMove(from: "\(t.path)/lib/IMG_1.MOV", to: "\(t.path)/lib/2025/IMG_1.MOV")])
        XCTAssertTrue(out.isEmpty, "moving only the Live Photo's movie would break it")
    }

    func testReviewMovesTakeCompanionsAlong() throws {
        let t = TempDir()
        t.write("b/IMG_1.HEIC", "h")
        t.write("b/IMG_1.MOV", "m")
        let extra = IndexedFile(path: "\(t.path)/b/IMG_1.HEIC", root: t.path, size: 1, modified: Date(), sha256: "x", kind: .photo)
        let g = DuplicateGroup(kind: .exact, keep: photo("a/IMG_1.HEIC"), extras: [extra])
        let moves = AssetGroups.expand(DuplicateFinder.reviewMoves(for: [g], reviewRoot: "\(t.path)/Review"))
        XCTAssertEqual(Set(moves.map(\.from)), ["\(t.path)/b/IMG_1.HEIC", "\(t.path)/b/IMG_1.MOV"])
    }

    func testPairsAreNeverDuplicatesOfEachOther() {
        let h: UInt64 = 0xF0F0_F0F0_F0F0_F0F0
        let jpg = photo("D/DSC_1.JPG", w: 4000, h: 3000, phash: h)
        let raw = photo("D/DSC_1.NEF", w: 4000, h: 3000, phash: h ^ 1)
        let live = IndexedFile(path: "/r/D/DSC_1.MOV", root: "/r", size: 5, modified: Date(), sha256: "m", kind: .video)
        XCTAssertTrue(DuplicateFinder().findAllGroups(in: [jpg, raw, live]).isEmpty)
        // A real WhatsApp copy of the same picture is still found, and the pair's JPEG is kept.
        let wa = photo("W/IMG-WA0001.jpg", w: 1600, h: 1200, phash: h ^ 3)
        let groups = DuplicateFinder().findAllGroups(in: [jpg, raw, live, wa])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].keep.path, jpg.path)
        XCTAssertEqual(groups[0].extras.map(\.path), [wa.path])
    }

    func testExactCopyNextToItsPairIsKept() {
        let a = photo("a/DSC_1.JPG", sha: "same")
        let raw = photo("a/DSC_1.NEF", sha: "raw")
        let loose = photo("b/x/DSC_1.JPG", sha: "same")   // same size, shorter path would not win anyway
        let shortLoose = IndexedFile(path: "/r/DSC_1.JPG", root: "/r", size: 1000, modified: Date(timeIntervalSince1970: 0),
                                     sha256: "same", kind: .photo, pixelWidth: 100, pixelHeight: 100)
        let g = DuplicateFinder().findGroups(in: [a, raw, loose, shortLoose])
        let exact = g.first { $0.kind == .exact }
        XCTAssertEqual(exact?.keep.path, a.path, "parking it would take the RAW along")
    }
}

final class SameImageClusterTests: XCTestCase {
    func testChainDoesNotJoinEndsThatDiffer() {
        // A~B (4 bits), B~C (4 bits), A and C differ by 8 bits (> 6).
        let a: UInt64 = 0
        let b: UInt64 = 0b1111
        let c: UInt64 = 0b1111_1111
        XCTAssertEqual(PerceptualHash.distance(a, c), 8)
        let groups = DuplicateFinder.cluster([a, b, c], maxDistance: 6)
        XCTAssertEqual(groups, [[0, 1], [2]], "C is not a copy of A, so it is left on its own")
    }

    func testEveryMemberIsCloseToTheKeptPhoto() {
        // Best first: a big original, then two smaller copies along a chain.
        let base: UInt64 = 0xAAAA_0000_0000_0000  // 0 means "no hash" and is skipped
        let a = photo("a.jpg", w: 4000, h: 3000, phash: base)
        let b = photo("b.jpg", w: 2000, h: 1500, phash: base ^ 0b1111)
        let c = photo("c.jpg", w: 1000, h: 750, phash: base ^ 0b1111_1111)
        let d = photo("d.jpg", w: 800, h: 600, phash: base ^ 0b1111_1110)  // close to c (1 bit), far from a
        let groups = DuplicateFinder().findGroups(in: [c, a, d, b])
        for g in groups {
            for e in g.extras {
                XCTAssertLessThanOrEqual(PerceptualHash.distance(g.keep.perceptualHash!, e.perceptualHash!), 6)
            }
        }
        let byKeep = Dictionary(uniqueKeysWithValues: groups.map { ($0.keep.path, Set($0.extras.map(\.path))) })
        XCTAssertEqual(byKeep[a.path], [b.path])
        XCTAssertEqual(byKeep[c.path], [d.path], "the leftovers form their own group")
    }
}

final class ReviewShelfTests: XCTestCase {
    func testReviewRootsForEveryKindOfSetup() {
        var c = LibraryConfig()
        c.organizeMode = .inPlace
        c.folders = [SourceFolder(path: "/Users/me", role: .everything)]
        XCTAssertEqual(c.reviewRoot, "/Users/me/Hearthbox Review")
        XCTAssertEqual(c.reviewRoots, ["/Users/me/Hearthbox Review", "/Users/me/Review (duplicates)"])
        XCTAssertTrue(c.excludedPaths(whenScanning: "/Users/me").contains("/Users/me/Review (duplicates)"))
        c.folders = [SourceFolder(path: "/Users/me/Documents", role: .documents)]
        XCTAssertEqual(c.reviewRoot, "/Users/me/Documents/Hearthbox Review", "documents-only setups get one too")
        c.libraryPath = "/Users/me/Library Folder"
        XCTAssertEqual(c.reviewRoot, "/Users/me/Library Folder/Hearthbox Review")
    }

    func testReasons() {
        XCTAssertEqual(ReviewShelf.reason(forRelativePath: "Duplicates/2024/a.jpg", legacy: false), "Duplicates")
        XCTAssertEqual(ReviewShelf.reason(forRelativePath: "Cleanup/Screenshots/s.png", legacy: false), "Cleanup › Screenshots")
        XCTAssertEqual(ReviewShelf.reason(forRelativePath: "Similar shots/a.jpg", legacy: true), "Similar shots")
        // The old folder kept duplicates under their own folders at the top.
        XCTAssertEqual(ReviewShelf.reason(forRelativePath: "2024/Trip/a.jpg", legacy: true), "Duplicates")
        XCTAssertEqual(ReviewShelf.reason(forRelativePath: "a.jpg", legacy: true), "Duplicates")
    }

    func testListRestoreAndTrash() throws {
        let t = TempDir()
        let src = t.write("Pictures/Trip/a.jpg", "dup").standardizedFileURL.path
        t.write("Review (duplicates)/2019/old.jpg", "parked by an old version")
        let index = try FileIndex.inMemory()
        var c = LibraryConfig()
        c.folders = [SourceFolder(path: t.path, role: .everything)]
        let review = c.reviewRoot!
        let g = DuplicateGroup(kind: .exact, keep: photo("keep.jpg"),
                               extras: [IndexedFile(path: src, root: t.path, size: 3, modified: Date(), sha256: "x", kind: .photo)])
        let r = try FileMover(index: index).apply(DuplicateFinder.reviewMoves(for: [g], reviewRoot: review), label: "Parked")
        XCTAssertEqual(r.moved, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(review)/Duplicates/Pictures/Trip/a.jpg"))

        let items = ReviewShelf.items(roots: c.reviewRoots, index: index)
        XCTAssertEqual(items.count, 2)
        let parked = try XCTUnwrap(items.first { $0.name == "a.jpg" })
        XCTAssertEqual(parked.reason, "Duplicates")
        XCTAssertEqual(parked.originalPath, src)
        let old = try XCTUnwrap(items.first { $0.name == "old.jpg" })
        XCTAssertNil(old.originalPath, "no journal entry: cannot be restored automatically")
        XCTAssertEqual(old.reason, "Duplicates")

        XCTAssertEqual(ReviewShelf.restoreMoves(items), [PlannedMove(from: parked.path, to: src)])
        let back = try FileMover(index: index).apply(ReviewShelf.restoreMoves(items), label: "Restored")
        XCTAssertEqual(back.moved, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: src))

        // Trash goes through the given function (the real one is Finder's Trash).
        var trashed: [String] = []
        let failed = ReviewShelf.trash([old], index: index) { trashed.append($0.path) }
        XCTAssertTrue(failed.isEmpty)
        XCTAssertEqual(trashed, [old.path])
    }

    func testExpiry() {
        let now = Date()
        let fresh = ReviewItem(path: "/r/a", reason: "x", size: 1, parkedAt: now.addingTimeInterval(-29 * 86_400), originalPath: nil)
        let old = ReviewItem(path: "/r/b", reason: "x", size: 1, parkedAt: now.addingTimeInterval(-31 * 86_400), originalPath: nil)
        XCTAssertEqual(ReviewShelf.expired([fresh, old], now: now), [old])
        XCTAssertFalse(LibraryConfig().autoTrashReview, "off by default")
    }
}

final class OrganizeVideosTests: XCTestCase {
    func testVideosAreOrganizedByDateAndLivePhotoMoviesFollowTheirPhoto() throws {
        let t = TempDir()
        t.write("in/IMG_1.HEIC", "h")
        t.write("in/IMG_1.MOV", "live")
        t.write("in/trip.mp4", "video")
        let cal = Calendar(identifier: .gregorian)
        let jan = cal.date(from: DateComponents(year: 2024, month: 1, day: 5))!
        let mar = cal.date(from: DateComponents(year: 2025, month: 3, day: 2))!
        let heic = IndexedFile(path: "\(t.path)/in/IMG_1.HEIC", root: t.path, size: 1, modified: mar, sha256: "a", kind: .photo, captured: jan)
        let live = IndexedFile(path: "\(t.path)/in/IMG_1.MOV", root: t.path, size: 1, modified: mar, sha256: "b", kind: .video)
        let mp4 = IndexedFile(path: "\(t.path)/in/trip.mp4", root: t.path, size: 1, modified: mar, sha256: "c", kind: .video)
        let lib = "\(t.path)/Photos"
        let moves = AssetGroups.expand(PhotoOrganizer.plan([heic, live, mp4], layout: .byYear, libraryRoot: lib, calendar: cal))
        let to = Dictionary(uniqueKeysWithValues: moves.map { ($0.from, $0.to) })
        XCTAssertEqual(to[mp4.path], "\(lib)/2025/2025-03/trip.mp4")
        XCTAssertEqual(to[heic.path], "\(lib)/2024/2024-01/IMG_1.HEIC")
        XCTAssertEqual(to[live.path], "\(lib)/2024/2024-01/IMG_1.MOV", "with its photo, not by its own file date")
    }
}

final class DocumentPackageTests: XCTestCase {
    func testPackagesAreOneDocumentAndSingleFilesAreIndexedToo() throws {
        let t = TempDir()
        t.write("Docs/Plan.pages/Index.zip", "index bytes")
        t.write("Docs/Plan.pages/Data/image.png", "png bytes")
        t.write("Docs/Plan.pages/QuickLook/Preview.pdf", "pdf")
        t.write("Docs/Budget.numbers", "single-file numbers (a zip)")
        t.write("Docs/Notes.rtfd/TXT.rtf", "{\\rtf1 hello}")
        let index = try FileIndex.inMemory()
        let scanner = OrganizerCore.Scanner(index: index)
        try scanFully(scanner, t.url)
        let docs = try index.files(kind: .document).map { ($0.path as NSString).lastPathComponent }.sorted()
        XCTAssertEqual(docs, ["Budget.numbers", "Notes.rtfd", "Plan.pages"], "nothing inside a package is indexed on its own")
        let plan = try XCTUnwrap(try index.file(at: "\(t.path)/Docs/Plan.pages"))
        XCTAssertEqual(plan.size, Int64("index bytes".utf8.count + "png bytes".utf8.count + "pdf".utf8.count))
        XCTAssertFalse(plan.sha256.isEmpty)

        // Same content elsewhere: same fingerprint (so duplicates and backup verification work).
        t.write("Copy/Plan.pages/Index.zip", "index bytes")
        t.write("Copy/Plan.pages/Data/image.png", "png bytes")
        t.write("Copy/Plan.pages/QuickLook/Preview.pdf", "pdf")
        XCTAssertEqual(try Fingerprint.sha256(of: t.url.appendingPathComponent("Copy/Plan.pages")), plan.sha256)
        t.write("Copy/Plan.pages/Data/image.png", "changed")
        XCTAssertNotEqual(try Fingerprint.sha256(of: t.url.appendingPathComponent("Copy/Plan.pages")), plan.sha256)
    }
}
