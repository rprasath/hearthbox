import XCTest
@testable import OrganizerCore

final class LibraryBasesTests: XCTestCase {
    func file(_ path: String, _ kind: FileKind, size: Int64 = 1000, date: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> IndexedFile {
        IndexedFile(path: path, root: (path as NSString).deletingLastPathComponent, size: size, modified: date, sha256: "s-" + path, kind: kind)
    }

    func testOneLibraryFolderBecomesThreeBasesWithoutMoves() throws {
        // Settings saved by 1.0: one library folder.
        let old = #"{"organizeMode":"libraryFolder","libraryPath":"/Volumes/Big/Library","folders":[]}"#
        let c = try JSONDecoder().decode(LibraryConfig.self, from: Data(old.utf8))
        XCTAssertEqual(c.documentsBase, "/Volumes/Big/Library/Documents")
        XCTAssertEqual(c.photosBase, "/Volumes/Big/Library/Photos")
        // Videos were filed with photos: they stay there.
        XCTAssertEqual(c.videoLibraryRoot, "/Volumes/Big/Library/Photos")
        XCTAssertEqual(c.photoLibraryRoot, "/Volumes/Big/Library/Photos")
        XCTAssertEqual(c.documentLibraryRoot, "/Volumes/Big/Library/Documents")
        XCTAssertEqual(c.libraryRoots, ["/Volumes/Big/Library"])
        XCTAssertEqual(c.sourceRoots, ["/Volumes/Big/Library"])
        XCTAssertEqual(c.reviewRoot, "/Volumes/Big/Library/" + ReviewFolder.name)
        // Organizing the library as it is moves nothing.
        let photo = file("/Volumes/Big/Library/Photos/2023/2023-11/IMG_1.HEIC", .photo)
        let video = file("/Volumes/Big/Library/Photos/2023/2023-11/clip.mp4", .video)
        let cal = Calendar(identifier: .gregorian)
        var utc = cal; utc.timeZone = TimeZone(identifier: "UTC")!
        let moves = PhotoOrganizer.plan([photo, video], layout: .byYear, libraryRoot: c.photoLibraryRoot!, videoRoot: c.videoLibraryRoot, calendar: utc)
        XCTAssertTrue(moves.isEmpty, "\(moves)")
        // Saved again, it reads back the same.
        let again = try JSONDecoder().decode(LibraryConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(again, c)
        // Settings without a library stay without one.
        let none = try JSONDecoder().decode(LibraryConfig.self, from: Data(#"{"organizeMode":"inPlace","folders":[]}"#.utf8))
        XCTAssertNil(none.documentsBase)
        XCTAssertTrue(none.libraryRoots.isEmpty)
    }

    func testRoutingByKindKeepsLivePhotoMoviesWithTheirPhoto() {
        var c = LibraryConfig()
        c.organizeMode = .libraryFolder
        c.documentsBase = "/Users/me/Documents"
        c.photosBase = "/Volumes/Big/Hearthbox Photos"
        c.videosBase = "/Volumes/Big/Hearthbox Videos"
        XCTAssertEqual(c.libraryRoot(for: .document), "/Users/me/Documents")
        XCTAssertEqual(c.libraryRoot(for: .photo), "/Volumes/Big/Hearthbox Photos")
        XCTAssertEqual(c.libraryRoot(for: .video), "/Volumes/Big/Hearthbox Videos")
        XCTAssertEqual(Set(c.libraryRoots), ["/Users/me/Documents", "/Volumes/Big/Hearthbox Photos", "/Volumes/Big/Hearthbox Videos"])
        XCTAssertTrue(c.isInLibrary("/Volumes/Big/Hearthbox Videos/2023/a.mov"))

        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let files = [file("/in/IMG_1.HEIC", .photo), file("/in/IMG_1.MOV", .video), file("/in/birthday.mp4", .video)]
        let moves = PhotoOrganizer.plan(files, layout: .byYear, libraryRoot: c.photoLibraryRoot!, videoRoot: c.videoLibraryRoot, calendar: utc)
        let to = Dictionary(uniqueKeysWithValues: moves.map { (m: PlannedMove) -> (String, String) in (m.from, m.to) })
        XCTAssertEqual(to["/in/IMG_1.HEIC"], "/Volumes/Big/Hearthbox Photos/2023/2023-11/IMG_1.HEIC")
        XCTAssertEqual(to["/in/IMG_1.MOV"], "/Volumes/Big/Hearthbox Photos/2023/2023-11/IMG_1.MOV", "a Live Photo's movie stays with its photo")
        XCTAssertEqual(to["/in/birthday.mp4"], "/Volumes/Big/Hearthbox Videos/2023/2023-11/birthday.mp4")

        // Dropped files and One library's copy-in route the same way.
        let docs = [file("/in/tax.pdf", .document)]
        let drop = DropSort.plan(files + docs, analyses: [:], photoRoot: c.photoLibraryRoot, documentRoot: c.documentLibraryRoot,
                                 videoRoot: c.videoLibraryRoot, layout: .byYear, calendar: utc)
        XCTAssertTrue(drop.contains { $0.to.hasPrefix("/Users/me/Documents/") && $0.from == "/in/tax.pdf" })
        XCTAssertTrue(drop.contains { $0.to.hasPrefix("/Volumes/Big/Hearthbox Videos/") && $0.from == "/in/birthday.mp4" })
        let copies = OneLibrary.plan(files + docs, libraryRoot: c.libraryRoots[0], photoRoot: c.photoLibraryRoot!, documentRoot: c.documentLibraryRoot!,
                                     videoRoot: c.videoLibraryRoot, libraryRoots: c.libraryRoots, layout: .byYear, home: "/Users/me",
                                     listDirectory: { _ in [] })
        XCTAssertTrue(copies.contains { $0.from == "/in/birthday.mp4" && $0.to.hasPrefix("/Volumes/Big/Hearthbox Videos/") })
        XCTAssertTrue(copies.contains { $0.from == "/in/tax.pdf" && $0.to.hasPrefix("/Users/me/Documents/Unsorted/") })
        // A file already in any base counts as in the library.
        XCTAssertEqual(OneLibrary.place(of: "/Volumes/Big/Hearthbox Videos/x.mp4", libraryRoots: c.libraryRoots, home: "/Users/me").kind, .library)
    }

    func testDefaultsPreferTheLargestDriveOutsideICloudAndThePool() {
        let d = LibraryBases.defaults(home: "/Users/me", drives: [
            LibraryBases.Candidate(mountPath: "/Volumes/Pool1", free: 3_000_000_000_000),
            LibraryBases.Candidate(mountPath: "/Volumes/Big", free: 2_000_000_000_000),
            LibraryBases.Candidate(mountPath: "/Volumes/Small", free: 100_000_000_000),
        ], poolMounts: ["/Volumes/Pool1"])
        XCTAssertEqual(d[.documents], "/Users/me/Documents")
        XCTAssertEqual(d[.photos], "/Volumes/Big/Hearthbox Photos")
        XCTAssertEqual(d[.videos], "/Volumes/Big/Hearthbox Videos")
        let none = LibraryBases.defaults(home: "/Users/me", drives: [], poolMounts: [])
        XCTAssertEqual(none[.photos], "/Users/me/Pictures/Hearthbox Photos")
        XCTAssertEqual(none[.videos], "/Users/me/Movies/Hearthbox Videos")
    }

    func testSizePreviewAndICloudWarning() {
        let home = "/Users/me", synced = ["/Users/me/Documents"]
        let bases = ["/Users/me/Documents", "/Volumes/Big/Hearthbox Photos", "/Volumes/Big/Hearthbox Videos"]
        let gb: Int64 = 1_000_000_000
        let moves: [(to: String, size: Int64, kind: FileKind)] = [
            ("/Users/me/Documents/Tax/a.pdf", 2 * gb, .document),
            ("/Users/me/Documents/Tax/b.pdf", 1 * gb, .document),
            ("/Volumes/Big/Hearthbox Photos/2023/x.heic", 4 * gb, .photo),
            ("/Volumes/Big/Hearthbox Videos/2023/y.mov", 30 * gb, .video),
        ]
        let free: (String) -> Int64 = { $0.hasPrefix("/Volumes/Big") ? 20 * gb : 100 * gb }
        let isICloud: (String) -> Bool = { LibraryBases.isICloud($0, home: home, syncedFolders: synced) }
        var p = LibraryBases.preview(moves, bases: bases, free: free, isICloud: isICloud)
        XCTAssertEqual(p.destinations.map(\.root), bases)
        XCTAssertEqual(p.destinations[0].files, 2)
        XCTAssertEqual(p.destinations[0].bytes, 3 * gb)
        XCTAssertTrue(p.destinations[0].isICloud)
        XCTAssertEqual(p.iCloudBytes, 3 * gb)
        XCTAssertFalse(p.iCloudWarning, "3 GB is under the 5 GB default")
        // The videos drive is 10 GB short: blocked, and said in GB.
        XCTAssertEqual(p.destinations[2].shortBytes, 10 * gb)
        XCTAssertTrue(p.blocked)
        XCTAssertTrue(p.lines.contains { $0.contains("short on that drive") })
        XCTAssertEqual(p.totalBytes, 37 * gb)

        // Photos into an iCloud folder: amber, and the advice to keep them outside iCloud.
        p = LibraryBases.preview([("/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Photos/a.heic", 6 * gb, .photo)],
                                 bases: ["/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Photos"], free: { _ in 50 * gb }, isICloud: isICloud)
        XCTAssertTrue(p.iCloudWarning)
        XCTAssertFalse(p.blocked)
        XCTAssertTrue(p.lines.last?.contains("iCloud plan may fill up") == true)
        XCTAssertTrue(p.lines.last?.contains("better kept in a folder outside iCloud") == true)
        XCTAssertFalse(p.lines.joined().contains("TB left"), "no quota number is claimed")
    }

    func testICloudSyncedDocumentsCountAsICloudDrive() {
        let home = "/Users/me"
        XCTAssertEqual(SystemVolumeProbe.cloudService(for: "/Users/me/Documents/Tax", home: home, syncedFolders: ["/Users/me/Documents"]), "iCloud Drive")
        XCTAssertNil(SystemVolumeProbe.cloudService(for: "/Users/me/Documents/Tax", home: home, syncedFolders: []))
        XCTAssertNil(SystemVolumeProbe.cloudService(for: "/Users/me/Documents2/x", home: home, syncedFolders: ["/Users/me/Documents"]))
        XCTAssertEqual(SystemVolumeProbe.cloudService(for: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/a", home: home), "iCloud Drive")
    }

    func testSharedMacOwnershipCoversEveryBase() {
        let owners = FolderOwners.defaults(me: "mac-1", role: .home, libraries: ["/Users/me/Documents", "/Volumes/Big/Hearthbox Photos"],
                                           drives: [], home: "/Users/me", ownFolders: [])
        XCTAssertEqual(owners["/Users/me/Documents"], "mac-1")
        XCTAssertEqual(owners["/Volumes/Big/Hearthbox Photos"], "mac-1")
    }
}

/// iCloud-only files in a library base are downloaded and backed up; iCloud counts as a copy.
final class LibraryCloudBackupTests: XCTestCase {
    final class FakeUbiquity: UbiquityProviding, @unchecked Sendable {
        let lock = NSLock()
        var evicted: Set<String>
        var requested: [String] = []
        init(_ evicted: Set<String>) { self.evicted = evicted }
        func isEvicted(_ path: String) -> Bool { lock.withLock { evicted.contains(path) } }
        func startDownloading(_ path: String) throws { lock.withLock { requested.append(path); evicted.remove(path) } }
    }

    func testEvictedLibraryDocumentsAreDownloadedAndBackedUp() throws {
        let w = try PoolTests.World()
        w.drive("A", capacity: 10_000_000)
        let doc = w.file("Tax/2023 return.pdf", bytes: 3000)
        let big = w.file("Videos/long.mov", bytes: 5000)
        w.file("Photos/p.jpg", bytes: 2000)
        try w.scan()
        try w.add("A")
        // Optimize Mac Storage: these two are only in iCloud (no fingerprint).
        for p in [doc, big] { try w.index.db.execute("UPDATE files SET cloud=1, sha256='' WHERE path=?", [p]) }
        let provider = FakeUbiquity([doc, big])
        var fetch = LibraryCloudFetch(index: w.index, bases: [w.library], provider: provider, free: { _ in 100_000_000_000 })
        fetch.maxMediaBytes = 4000      // the video is over the limit
        fetch.reserveBytes = 1_000_000
        var e = w.engine
        e.cloudFetch = fetch
        var r = try e.step(limit: 1000)
        XCTAssertEqual(provider.requested, [doc], "documents are downloaded; the large video waits for an OK")
        XCTAssertEqual(r.cloudWaiting, 2)
        r = try e.step(limit: 1000)
        XCTAssertEqual(r.cloudArrived, 1)
        let f = try XCTUnwrap(try w.index.file(at: doc))
        XCTAssertFalse(f.inCloud)
        XCTAssertFalse(f.sha256.isEmpty)
        XCTAssertEqual(try w.realCopies()[doc], 2, "the downloaded document now has its pool copy")
        XCTAssertTrue(try w.index.file(at: big)?.inCloud == true)

        // No room: nothing more is requested.
        provider.lock.withLock { provider.evicted.insert(doc) }
        try w.index.db.execute("UPDATE files SET cloud=1 WHERE path=?", [doc])
        var tight = LibraryCloudFetch(index: w.index, bases: [w.library], provider: provider, free: { _ in 500 })
        tight.reserveBytes = 0
        let rep = try tight.step()
        XCTAssertEqual(rep.noRoom, 2, "the document and the video both wait for room")
        XCTAssertEqual(provider.requested.count, 1)
    }

    func testICloudDocumentsPlusOnePoolCopyAreTwoCopies() throws {
        let w = try PoolTests.World()
        w.drive("A", capacity: 10_000_000)
        w.file("Tax/a.pdf", bytes: 3000)
        try w.scan()
        try w.add("A")
        // The library's Documents base is in iCloud Drive: that is one copy, on its own "drive".
        let e = PoolEngine(index: w.index, probe: w.probe, roots: [w.library], rootPhysical: [w.library: "cloud:iCloud Drive"], now: { w.clock })
        for _ in 0..<5 { if try !e.step(limit: 100).didWork { break } }
        var physical: [String: String] = [w.library: "cloud:iCloud Drive"]
        for m in try PoolStore.members(index: w.index) { physical[m.lastRoot] = m.physicalID }
        let report = try Protection.report(index: w.index, physical: physical)
        XCTAssertEqual(report.total, 1)
        XCTAssertTrue(report.allProtected, report.headline)
        // Without the pool copy, iCloud alone is one copy.
        let alone = try Protection.report(index: w.index, physical: [w.library: "cloud:iCloud Drive"])
        XCTAssertFalse(alone.allProtected)
    }
}
