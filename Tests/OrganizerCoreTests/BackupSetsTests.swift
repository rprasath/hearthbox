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

/// Set HEARTHBOX_DISK_TESTS=1: an old drive, a library drive and two 2 GB backup drives, each its
/// own disk image. Organize copies the old drive into the library, Backup 1 and Backup 2 copy the
/// library, every copy is checked, and the old drive is offered for clearing only at 3 copies.
final class BackupSetsDiskTests: XCTestCase {
    func testDiskImagesBackup1And2EndToEnd() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEARTHBOX_DISK_TESTS"] == "1")
        let t = TempDir()
        @discardableResult func run(_ args: [String]) -> String {
            let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst())
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
            try? p.run(); p.waitUntilExit()
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        var devs: [String] = []
        for n in ["HBE2EOld", "HBE2ELib", "HBE2EBack1", "HBE2EBack2"] {
            run(["/usr/bin/hdiutil", "create", "-size", "2g", "-type", "SPARSE", "-fs", "HFS+", "-volname", n, t.path + "/\(n)"])
            let out = run(["/usr/bin/hdiutil", "attach", "-nobrowse", t.path + "/\(n).sparseimage"])
            if let d = out.split(separator: "\n").first?.split(separator: " ").first.map(String.init) { devs.append(d) }
        }
        _ = devs
        defer { for n in ["HBE2EOld", "HBE2ELib", "HBE2EBack1", "HBE2EBack2"] { run(["/usr/bin/hdiutil", "detach", "-force", "/Volumes/" + n]) } }
        let old = "/Volumes/HBE2EOld", libDrive = "/Volumes/HBE2ELib", b1 = "/Volumes/HBE2EBack1", b2 = "/Volumes/HBE2EBack2"
        for v in [old, libDrive, b1, b2] {
            for _ in 0..<40 where !FileManager.default.fileExists(atPath: v) { Thread.sleep(forTimeInterval: 0.25) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: v), v)
        }
        func write(_ path: String, _ bytes: Int, seed: Int) throws {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            var g = UInt64(seed &* 2654435761 &+ 1)
            var d = Data(count: bytes)
            d.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
                for i in 0..<bytes { g = g &* 6364136223846793005 &+ 1442695040888963407; p[i] = UInt8(truncatingIfNeeded: g >> 33) }
            }
            try d.write(to: URL(fileURLWithPath: path))
        }
        // The old drive: a named trip, a camera dump, documents and a video (about 60 MB).
        for i in 0..<20 { try write(old + "/Pictures/Goa trip/IMG_\(i).jpg", 1_500_000, seed: i) }
        for i in 20..<30 { try write(old + "/DCIM/100APPLE/IMG_\(i).jpg", 1_000_000, seed: i) }
        for i in 0..<8 { try write(old + "/Docs/Taxes 2023/form\(i).pdf", 200_000, seed: 100 + i) }
        try write(old + "/Movies/clip.mov", 15_000_000, seed: 500)

        let index = try FileIndex.inMemory()
        _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: old))
        let lib = libDrive + "/Library"
        let plan = OneLibrary.plan(try index.files(), libraryRoot: lib, photoRoot: lib + "/Photos", documentRoot: lib + "/Documents",
                                   videoRoot: lib + "/Videos", libraryRoots: [lib + "/Photos", lib + "/Videos", lib + "/Documents"],
                                   layout: .byYear, home: t.path + "/home", sameVolume: OneLibrary.VolumeMatcher().same, keepNamedFolders: true)
        XCTAssertEqual(plan.count, 39)
        XCTAssertTrue(plan.allSatisfy { !$0.move }, "another drive: copied, not moved")
        XCTAssertTrue(plan.contains { $0.to == lib + "/Photos/Goa trip/IMG_0.jpg" })
        XCTAssertTrue(plan.contains { $0.to == lib + "/Documents/Taxes 2023/form0.pdf" })
        let copied = try OneLibrary.copy(plan, index: index, label: "test")
        XCTAssertEqual(copied.copied, 39)
        for b in ["Photos", "Videos", "Documents"] { _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: lib + "/" + b)) }

        // Backup 1 and 2 are on different physical disks, neither the library's.
        let probe = SystemVolumeProbe()
        let ids = [libDrive, b1, b2].map { probe.facts(for: $0)?.physicalID }
        XCTAssertEqual(Set(ids.compactMap { $0 }).count, 3, "three disk images, three physical disks: \(ids)")
        let t1 = BackupTarget(drive: b1, physicalID: ids[1]), t2 = BackupTarget(drive: b2, physicalID: ids[2])
        XCTAssertNotNil(BackupSets.problem(physicalID: ids[0], libraryPhysical: [ids[0]!], other: nil))
        XCTAssertNotNil(BackupSets.problem(physicalID: ids[1], libraryPhysical: [ids[0]!], other: t1))
        XCTAssertNil(BackupSets.problem(physicalID: ids[2], libraryPhysical: [ids[0]!], other: t1))

        let roots = [lib + "/Photos", lib + "/Videos", lib + "/Documents"]
        func clearable(_ targets: [BackupTarget]) throws -> [OneLibrary.ClearCandidate] {
            let files = try index.files()
            let copies = OneLibrary.copiesOutside(poolCopies: try BackupSets.copies(index, targets: targets), files: files, libraryRoots: roots)
            return OneLibrary.safeToClear(files, copies: copies, libraryRoots: roots, home: t.path + "/home", minCopies: 3)
        }
        XCTAssertTrue(try clearable([t1, t2]).isEmpty, "library only: 1 copy")

        let r1 = try BackupSets.run(index, t1, photosBase: lib + "/Photos", videosBase: lib + "/Videos", documentsBase: lib + "/Documents")
        XCTAssertEqual(r1.copied, 39); XCTAssertTrue(r1.failed.isEmpty); XCTAssertFalse(r1.full)
        XCTAssertTrue(try clearable([t1, t2]).isEmpty, "library + Backup 1: 2 copies, not yet")

        let r2 = try BackupSets.run(index, t2, photosBase: lib + "/Photos", videosBase: lib + "/Videos", documentsBase: lib + "/Documents",
                                    others: [t1])
        XCTAssertEqual(r2.copied, 39); XCTAssertEqual(r2.relocated, 0)

        // Every copy on both drives matches the library's fingerprint.
        var checked = 0
        for f in try index.files() where roots.contains(f.root) {
            let rel = f.relativePath
            for tgt in [t1, t2] {
                let kind: LibraryBases.Kind = f.root.hasSuffix("/Photos") ? .photos : f.root.hasSuffix("/Videos") ? .videos : .documents
                let copy = tgt.folder(for: kind) + "/" + rel
                XCTAssertEqual(try Fingerprint.sha256(of: URL(fileURLWithPath: copy)), f.sha256, copy)
                checked += 1
            }
        }
        XCTAssertEqual(checked, 78)
        let videos = try FileManager.default.subpathsOfDirectory(atPath: t1.videos)
        XCTAssertTrue(videos.contains { $0.hasSuffix("clip.mov") }, "the video went to Backup 1's Videos folder")
        XCTAssertTrue(FileManager.default.fileExists(atPath: t2.documents + "/Taxes 2023/form7.pdf"))

        // Now 3 copies: the old drive's folders can be cleared.
        let clear = try clearable([t1, t2])
        XCTAssertFalse(clear.isEmpty)
        XCTAssertTrue(clear.allSatisfy { $0.folder.hasPrefix(old) })
        XCTAssertEqual(clear.reduce(0) { $0 + $1.files.count }, 39)

        // A second run copies nothing and checks copies; a damaged copy is found and copied again.
        try Data("damaged".utf8).write(to: URL(fileURLWithPath: t1.photos + "/Goa trip/IMG_3.jpg"))
        let again = try BackupSets.run(index, t1, photosBase: lib + "/Photos", videosBase: lib + "/Videos", documentsBase: lib + "/Documents",
                                       verifyFraction: 1)
        XCTAssertEqual(again.copied, 0)
        XCTAssertEqual(again.mismatched.count, 1)
        let fixed = try BackupSets.run(index, t1, photosBase: lib + "/Photos", videosBase: lib + "/Videos", documentsBase: lib + "/Documents")
        XCTAssertEqual(fixed.copied, 1)
        XCTAssertEqual(try Fingerprint.sha256(of: URL(fileURLWithPath: t1.photos + "/Goa trip/IMG_3.jpg")),
                       try index.file(at: lib + "/Photos/Goa trip/IMG_3.jpg")?.sha256)
    }
}
