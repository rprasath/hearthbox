import XCTest
@testable import OrganizerCore

/// 1.2.0: content already on the library's drive is moved into place (no space needed), the rest is
/// copied while there is room, and files already on backup drives count as their copies.
final class OrganizeInPlaceTests: XCTestCase {
    /// Paths under `<t>/Volumes/SSD` are one drive (the library's); everything else is another.
    func sameDrive(_ ssd: String) -> (String, String) -> Bool {
        { (a: String, b: String) -> Bool in a.hasPrefix(ssd + "/") == b.hasPrefix(ssd + "/") }
    }

    func world() throws -> (OneLibraryTests.World, String, String) {
        let w = try OneLibraryTests.World()
        let ssd = w.volumes + "/SSD"
        let lib = ssd + "/Library"
        w.write(ssd + "/Old/Photos/both.jpg", "photo on both")
        w.write(w.home + "/Pictures/both.jpg", "photo on both")
        w.write(ssd + "/Old/Photos/ssd-only.jpg", "only on the SSD")
        w.write(w.home + "/Pictures/mac-only.jpg", "only on the Mac")
        w.write(ssd + "/Old/Docs/tax.pdf", "%PDF tax")
        try w.scan([ssd + "/Old", w.home + "/Pictures"])
        return (w, ssd, lib)
    }

    func plan(_ w: OneLibraryTests.World, _ ssd: String, _ lib: String) -> [OneLibrary.PlannedCopy] {
        OneLibrary.plan(w.files, libraryRoot: lib, photoRoot: lib + "/Photos", documentRoot: lib + "/Documents",
                        layout: .byYear, home: w.home, volumes: w.volumes, sameVolume: sameDrive(ssd))
    }

    func testFilesOnTheLibraryDriveAreMovedTheRestCopied() throws {
        let (w, ssd, lib) = try world()
        let p = plan(w, ssd, lib)
        XCTAssertEqual(p.count, 4)
        // Content on both: the SSD copy is the one used, and it moves.
        let both = try XCTUnwrap(p.first { $0.from.hasSuffix("both.jpg") })
        XCTAssertTrue(both.from.hasPrefix(ssd + "/"))
        XCTAssertTrue(both.move)
        XCTAssertTrue(try XCTUnwrap(p.first { $0.from.hasSuffix("ssd-only.jpg") }).move)
        XCTAssertTrue(try XCTUnwrap(p.first { $0.from.hasSuffix("tax.pdf") }).move)
        XCTAssertFalse(try XCTUnwrap(p.first { $0.from.hasSuffix("mac-only.jpg") }).move, "a file from another drive is copied")
        // Without volume information nothing moves (as before).
        let old = OneLibrary.plan(w.files, libraryRoot: lib, photoRoot: lib + "/Photos", documentRoot: lib + "/Documents",
                                  layout: .byYear, home: w.home, volumes: w.volumes)
        XCTAssertFalse(old.contains { $0.move })
    }

    func testOrganizeMovesUndoablyAndCopiesOnlyWhatFits() throws {
        let (w, ssd, lib) = try world()
        let p = plan(w, ssd, lib)
        let moves = p.filter(\.move).map { PlannedMove(from: $0.from, to: $0.to) }
        let copies = p.filter { !$0.move }
        let shaBefore = try XCTUnwrap(w.index.file(at: ssd + "/Old/Photos/ssd-only.jpg")).sha256
        let moved = try FileMover(index: w.index).apply(moves, newRoots: [lib + "/Photos", lib + "/Documents"], label: "Organized")
        XCTAssertEqual(moved.moved, 3)
        for m in moves {
            XCTAssertFalse(FileManager.default.fileExists(atPath: m.from))
            XCTAssertTrue(FileManager.default.fileExists(atPath: m.to))
        }
        // The index follows the moved file and keeps its fingerprint: nothing to read again.
        let dest = try XCTUnwrap(moves.first { $0.from.hasSuffix("ssd-only.jpg") }).to
        XCTAssertEqual(try w.index.file(at: dest)?.sha256, shaBefore)
        // The SSD is full: the copy from the Mac is left where it is, with a message.
        let rep = try OneLibrary.copy(copies, index: w.index, label: "Organized", free: { (_: String) -> Int64? in 1000 })
        XCTAssertEqual(rep.copied, 0)
        XCTAssertNotNil(rep.stopped)
        XCTAssertTrue(FileManager.default.fileExists(atPath: w.home + "/Pictures/mac-only.jpg"))
        // Undo puts the moved files back.
        _ = try FileMover(index: w.index).undo(batch: moved.batch)
        for m in moves {
            XCTAssertTrue(FileManager.default.fileExists(atPath: m.from))
            XCTAssertFalse(FileManager.default.fileExists(atPath: m.to))
        }
    }

    func testPreviewCountsOnlyFilesThatChangeDrives() {
        var p = LibraryBases.preview([(to: "/L/Photos/a.jpg", size: 2_000_000_000, kind: .photo)], bases: ["/L/Photos"],
                                     free: { _ in 1_000_000_000 }, isICloud: { _ in false })
        p.sameDriveFiles = 5000
        p.sameDriveBytes = 400_000_000_000
        XCTAssertTrue(p.lines[0].contains("5,000 files move on the same drive"))
        XCTAssertTrue(p.lines[0].contains("0 GB needed"))
        XCTAssertTrue(p.lines[1].contains("1 file copied"))
        XCTAssertTrue(p.blocked, "only the copied file needs room")
    }

    func testFilesAlreadyOnABackupDriveCountAndAreKept() throws {
        let w = try PoolTests.World()
        w.drive("A", capacity: 1_000_000)
        try w.add("A")
        let lib = w.file("2023/beach.jpg", bytes: 3000)
        try w.scan()
        // The drive's old folder holds the same photo (and was scanned as one of your folders).
        let old = w.t.path + "/vol/A/Old Photos/beach copy.jpg"
        try FileManager.default.createDirectory(atPath: (old as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: lib, toPath: old)
        _ = try scanFully(Scanner(index: w.index), URL(fileURLWithPath: w.t.path + "/vol/A/Old Photos"))
        let sha = try XCTUnwrap(w.index.file(at: lib)).sha256
        let adopted = try w.engine.adoptedCopies()
        XCTAssertEqual(adopted.map(\.path), [old])
        XCTAssertEqual(try w.engine.verifiedPoolCopies()[sha], 1, "the existing file is a checked copy on drive A")
        // The pool sees two drives holding it and copies nothing more.
        try w.runUntilDone()
        let poolCopies = try w.index.db.query("SELECT COUNT(*) AS n FROM backups").first?.int("n") ?? 0
        XCTAssertEqual(poolCopies, 0, "no second copy of the same photo on the same drive")
        // Its folder is never offered as Safe to clear: it is the backup.
        let files = try w.index.files()
        let copies = OneLibrary.copiesOutside(poolCopies: try w.engine.verifiedPoolCopies(), files: files, libraryRoots: [w.library])
        XCTAssertFalse(OneLibrary.safeToClear(files, copies: copies, libraryRoots: [w.library], home: w.t.path + "/home",
                                              keep: Set(adopted.map(\.path))).contains { $0.folder.hasPrefix(w.t.path + "/vol/A") })
        // When the file changes, it no longer matches.
        try Data("edited".utf8).write(to: URL(fileURLWithPath: old))
        _ = try scanFully(Scanner(index: w.index), URL(fileURLWithPath: w.t.path + "/vol/A/Old Photos"))
        XCTAssertNil(try w.engine.verifiedPoolCopies()[sha])
    }

    /// Set HEARTHBOX_DISK_TESTS=1: a full "SSD" disk image that already holds most files, and a second
    /// drive. Organizing moves what is on the SSD into its library (0 bytes needed) and leaves the
    /// other drive's files where they are, because there is no room.
    func testDiskImagesFullSSDOrganizesInPlace() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEARTHBOX_DISK_TESTS"] == "1")
        let t = TempDir()
        @discardableResult func run(_ args: [String]) -> String {
            let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst())
            let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
            try? p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return String(decoding: d, as: UTF8.self)
        }
        var devs: [String] = []
        for (n, size) in [("HBOrgSSD", "60m"), ("HBOrgOther", "60m")] {
            run(["/usr/bin/hdiutil", "create", "-size", size, "-fs", "HFS+", "-volname", n, t.path + "/\(n).dmg"])
            let out = run(["/usr/bin/hdiutil", "attach", "-nobrowse", t.path + "/\(n).dmg"])
            if let d = out.split(separator: "\n").first?.split(separator: " ").first.map(String.init) { devs.append(d) }
        }
        defer { for d in devs { run(["/usr/bin/hdiutil", "detach", "-force", d]) } }
        let ssd = "/Volumes/HBOrgSSD", other = "/Volumes/HBOrgOther"
        for v in [ssd, other] { for _ in 0..<20 where !FileManager.default.fileExists(atPath: v) { Thread.sleep(forTimeInterval: 0.25) } }
        func write(_ path: String, _ bytes: Int, seed: Int) throws {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            var data = Data(count: bytes)
            data.withUnsafeMutableBytes { (b: UnsafeMutableRawBufferPointer) in
                for k in stride(from: 0, to: b.count, by: 101) { b[k] = UInt8(truncatingIfNeeded: k &* 31 &+ seed) }
            }
            try data.write(to: URL(fileURLWithPath: path))
        }
        for i in 0..<20 { try write(ssd + "/Old/Photos/IMG_\(i).jpg", 400_000, seed: i) }
        for i in 0..<5 { try write(ssd + "/Old/Docs/doc\(i).pdf", 30_000, seed: 100 + i) }
        for i in 0..<10 { try write(other + "/Photos/IMG_\(i).jpg", 400_000, seed: i) }          // same as on the SSD
        for i in 0..<3 { try write(other + "/Photos/unique\(i).jpg", 400_000, seed: 500 + i) }   // only here
        // Fill the SSD.
        let filler = ssd + "/filler"
        FileManager.default.createFile(atPath: filler, contents: nil)
        if let h = FileHandle(forWritingAtPath: filler) {
            let chunk = Data(count: 1_000_000)
            while (try? h.write(contentsOf: chunk)) != nil {}
            try? h.close()
        }
        XCTAssertTrue(DiskSpace.isLow(ssd))
        // With 0 bytes free macOS cannot even create the library's folders: nothing moves, nothing is lost.
        let index0 = try FileIndex.inMemory()
        _ = try scanFully(Scanner(index: index0), URL(fileURLWithPath: ssd + "/Old"))
        let lib0 = ssd + "/Hearthbox Library"
        let plan0 = OneLibrary.plan(try index0.files(), libraryRoot: lib0, photoRoot: lib0 + "/Photos", documentRoot: lib0 + "/Documents",
                                    layout: .byYear, home: "/nonexistent", sameVolume: OneLibrary.VolumeMatcher().same)
        let tried = try FileMover(index: index0).apply(plan0.filter(\.move).map { PlannedMove(from: $0.from, to: $0.to) },
                                                       newRoots: [lib0 + "/Photos"], label: "t")
        XCTAssertEqual(tried.moved + tried.skipped.count, 25)
        for f in try index0.files() { XCTAssertTrue(FileManager.default.fileExists(atPath: f.path), f.path) }
        // A couple of MB free is enough to organize in place.
        if let h = FileHandle(forWritingAtPath: filler) {
            let size = (try? h.seekToEnd()) ?? 0
            try h.truncate(atOffset: size > 3_000_000 ? size - 3_000_000 : 0)
            try h.close()
        }
        try? FileManager.default.removeItem(atPath: lib0)

        let index = try FileIndex.inMemory()
        for r in [ssd + "/Old", other + "/Photos"] { _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: r)) }
        let lib = ssd + "/Hearthbox Library"
        let volumes = OneLibrary.VolumeMatcher()
        let plan = OneLibrary.plan(try index.files(), libraryRoot: lib, photoRoot: lib + "/Photos", documentRoot: lib + "/Documents",
                                   layout: .byYear, home: "/nonexistent", sameVolume: volumes.same)
        let moves = plan.filter(\.move), copies = plan.filter { !$0.move }
        XCTAssertEqual(moves.count, 25, "everything already on the SSD moves")
        XCTAssertEqual(copies.count, 3, "only the three photos found nowhere else would be copied")
        XCTAssertTrue(moves.allSatisfy { $0.from.hasPrefix(ssd + "/") })

        let moved = try FileMover(index: index).apply(moves.map { PlannedMove(from: $0.from, to: $0.to) },
                                                      newRoots: [lib + "/Photos", lib + "/Documents"], label: "Organized")
        XCTAssertEqual(moved.moved, 25)
        XCTAssertTrue(moved.skipped.isEmpty)
        let rep = try OneLibrary.copy(copies, index: index, label: "Organized")
        XCTAssertEqual(rep.copied, 0)
        XCTAssertNotNil(rep.stopped, "no room on the SSD: stopped with a message")
        for c in copies { XCTAssertTrue(FileManager.default.fileExists(atPath: c.from)) }
        // Nothing was lost: every piece of content is still somewhere.
        let shas = Set(try index.files().filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.sha256))
        XCTAssertEqual(shas.count, 28)
    }
}
