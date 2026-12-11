import XCTest
@testable import OrganizerCore

/// Plan v2, 1.4.0: Organize keeps named folders whole; Backup 1 and 2 copy the library into
/// per-kind folders, adopt earlier copies on the same drive, and count toward Clear old copies.
final class BackupSetsTests: XCTestCase {
    func testNamedFoldersStayWholeLooseFilesByDate() throws {
        let w = try OneLibraryTests.World()
        let src = w.home + "/Pictures"
        w.write(src + "/Goa trip/IMG_1.jpg", "goa 1")
        w.write(src + "/Goa trip/Day 2/IMG_2.jpg", "goa 2")
        w.write(src + "/Goa trip/DCIM/IMG_3.jpg", "goa 3")
        w.write(src + "/DCIM/100APPLE/IMG_9.jpg", "camera dump")
        w.write(src + "/loose.jpg", "loose")
        w.write(w.home + "/Documents/Taxes 2023/return.pdf", "%PDF ret")
        try w.scan([src, w.home + "/Documents"])
        let lib = w.library
        let plan = OneLibrary.plan(w.files, libraryRoot: lib, photoRoot: lib + "/Photos", documentRoot: lib + "/Documents",
                                   layout: .byYear, home: w.home, keepNamedFolders: true)
        func to(_ suffix: String) -> String? { plan.first { $0.from.hasSuffix(suffix) }?.to }
        XCTAssertEqual(to("/Goa trip/IMG_1.jpg"), lib + "/Photos/Goa trip/IMG_1.jpg")
        XCTAssertEqual(to("/Day 2/IMG_2.jpg"), lib + "/Photos/Day 2/IMG_2.jpg", "the nearest named folder is the album")
        XCTAssertEqual(to("/DCIM/IMG_3.jpg"), lib + "/Photos/Goa trip/DCIM/IMG_3.jpg", "a camera folder inside an album stays in it")
        XCTAssertEqual(to("/Taxes 2023/return.pdf"), lib + "/Documents/Taxes 2023/return.pdf")
        let dump = try XCTUnwrap(to("IMG_9.jpg")), loose = try XCTUnwrap(to("loose.jpg"))
        XCTAssertFalse(dump.contains("DCIM"), "camera dumps are sorted by date")
        XCTAssertTrue(dump.hasPrefix(lib + "/Photos/20"))
        XCTAssertTrue(loose.hasPrefix(lib + "/Photos/20"))
    }

    func testTargetsMigrationAndRules() {
        let vr: (String) -> String? = { p in
            let parts = p.split(separator: "/"); return parts.count >= 2 && parts[0] == "Volumes" ? "/Volumes/" + parts[1] : "/"
        }
        let phys: (String) -> String? = { v in v == "/Volumes/Twin" ? "serial:A" : "serial:" + (v as NSString).lastPathComponent }
        let (b1, b2) = BackupSets.migrate(backupFolder: "/Volumes/A/Backup", extraFolders: ["/Volumes/Twin/x", "/Users/p/Google Drive"],
                                          poolMounts: ["/Volumes/C"], volumeRoot: vr, physical: phys)
        XCTAssertEqual(b1?.drive, "/Volumes/A")
        XCTAssertEqual(b1?.photos, "/Volumes/A/Hearthbox Backup/Photos")
        XCTAssertEqual(b2?.drive, "/Volumes/C", "the same physical disk under another name, and this Mac's disk, are skipped")
        let (n1, n2) = BackupSets.migrate(backupFolder: nil, extraFolders: [], poolMounts: [], volumeRoot: vr, physical: phys)
        XCTAssertNil(n1); XCTAssertNil(n2)
        XCTAssertNotNil(BackupSets.problem(physicalID: "serial:L", libraryPhysical: ["serial:L"], other: nil))
        XCTAssertNotNil(BackupSets.problem(physicalID: "serial:A", libraryPhysical: [], other: b1.map { var t = $0; t.physicalID = "serial:A"; return t }))
        XCTAssertNil(BackupSets.problem(physicalID: "serial:B", libraryPhysical: ["serial:L"], other: b1))
        let t = BackupTarget(drive: "/Volumes/A")
        XCTAssertEqual(BackupSets.jobs(t, photosBase: "/L/Photos", videosBase: "/L/Photos", documentsBase: "/L/Docs").map(\.dest),
                       [t.photos, t.documents], "videos kept with photos are backed up once")
        // Settings round trip.
        var c = LibraryConfig()
        c.backup1 = t; c.backupsMigrated = true
        let back = try! JSONDecoder().decode(LibraryConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.backup1, t)
        XCTAssertTrue(back.backgroundScheduler.poolOff)
        XCTAssertTrue(back.excludedPaths(whenScanning: "/Volumes/A").contains(t.photos))
    }

    func testBackupCopiesLibraryPerKindAdoptsOldCopiesAndCountsToward3() throws {
        let t = TempDir()
        let index = try FileIndex.inMemory()
        let lib = t.path + "/Library"
        func write(_ p: String, _ s: String) throws {
            try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(s.utf8).write(to: URL(fileURLWithPath: p))
        }
        try write(lib + "/Photos/Goa trip/a.jpg", "photo a")
        try write(lib + "/Photos/2020/b.jpg", "photo b")
        try write(lib + "/Videos/v.mov", "video v")
        try write(lib + "/Documents/Taxes/t.pdf", "%PDF t")
        for b in ["Photos", "Videos", "Documents"] { _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: lib + "/" + b)) }
        // An old backup on the same "drive" already holds photo a.
        let drive = t.path + "/Drive"
        try write(drive + "/Old backup/Pictures/a.jpg", "photo a")
        let sha = try XCTUnwrap(index.file(at: lib + "/Photos/Goa trip/a.jpg")).sha256
        try index.db.execute("INSERT INTO backups (path, dest_root, dest_path, sha256, copied_at, verified_at) VALUES (?,?,?,?,?,?)",
                             ["/old/source/a.jpg", drive + "/Old backup", drive + "/Old backup/Pictures/a.jpg", sha, Date(), Date()])
        let target = BackupTarget(drive: drive)
        let r = try BackupSets.run(index, target, photosBase: lib + "/Photos", videosBase: lib + "/Videos", documentsBase: lib + "/Documents")
        XCTAssertEqual(r.copied, 3)
        XCTAssertEqual(r.relocated, 1, "the old copy was moved into Backup's Photos folder, not copied")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.photos + "/Goa trip/a.jpg"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: drive + "/Old backup/Pictures/a.jpg"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.photos + "/2020/b.jpg"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.videos + "/v.mov"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.documents + "/Taxes/t.pdf"))
        let s = try BackupSets.status(index, target, photosBase: lib + "/Photos", videosBase: lib + "/Videos", documentsBase: lib + "/Documents")
        XCTAssertEqual(s.pendingFiles, 0)
        XCTAssertEqual(s.backedUp, 4)
        XCTAssertEqual(try BackupSets.copies(index, targets: [target])[sha], 1)

        // A second backup: with the library that makes 3 copies, so an old source copy can be cleared.
        let t2 = BackupTarget(drive: t.path + "/Drive2")
        let r2 = try BackupSets.run(index, t2, photosBase: lib + "/Photos", videosBase: lib + "/Videos", documentsBase: lib + "/Documents",
                                    others: [target])
        XCTAssertEqual(r2.relocated, 0, "Backup 1's copies are never taken by Backup 2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.photos + "/Goa trip/a.jpg"))
        let counts = try BackupSets.copies(index, targets: [target, t2])
        XCTAssertEqual(counts[sha], 2)
        try write(t.path + "/Old/Trip/a.jpg", "photo a")
        _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: t.path + "/Old"))
        let files = try index.files()
        let copies = OneLibrary.copiesOutside(poolCopies: counts, files: files, libraryRoots: [lib + "/Photos", lib + "/Videos", lib + "/Documents"])
        let clear = OneLibrary.safeToClear(files, copies: copies, libraryRoots: [lib + "/Photos", lib + "/Videos", lib + "/Documents"],
                                           home: t.path + "/home", minCopies: 3)
        XCTAssertEqual(clear.first?.folder, t.path + "/Old")
        let one = OneLibrary.copiesOutside(poolCopies: try BackupSets.copies(index, targets: [target]), files: files,
                                           libraryRoots: [lib + "/Photos", lib + "/Videos", lib + "/Documents"])
        XCTAssertTrue(OneLibrary.safeToClear(files, copies: one, libraryRoots: [lib + "/Photos"], home: t.path + "/home", minCopies: 3).isEmpty,
                      "with one backup, old copies are not cleared yet")
    }
}
