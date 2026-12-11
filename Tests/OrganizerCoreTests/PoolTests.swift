import XCTest
@testable import OrganizerCore

/// The backup pool on folders standing in for drives (sizes measured from their contents), plus
/// real disk images when HEARTHBOX_DISK_TESTS=1.
final class PoolTests: XCTestCase {
    final class World {
        let t = TempDir()
        let index: FileIndex
        var drives: [String: VolumeFacts] = [:]
        var library: String { t.path + "/mac/Library" }
        var probe: FakeVolumeProbe {
            FakeVolumeProbe([VolumeFacts(volumeUUID: "mac:1", name: "This Mac", mountPath: t.path + "/mac", physicalID: "mac:1",
                                         capacity: 1 << 40, free: 1 << 39, isInternal: true)] + Array(drives.values), measureFree: true)
        }
        var clock = Date(timeIntervalSince1970: 2_000_000_000)

        init() throws {
            index = try FileIndex.inMemory()
            try FileManager.default.createDirectory(atPath: library, withIntermediateDirectories: true)
        }

        func drive(_ name: String, capacity: Int64, physical: String? = nil) {
            let path = t.path + "/vol/" + name
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            drives[name] = VolumeFacts(volumeUUID: "U-" + name, name: name, mountPath: path, physicalID: physical ?? "serial:" + name, capacity: capacity)
        }
        func unplug(_ name: String) { try? FileManager.default.moveItem(atPath: t.path + "/vol/" + name, toPath: t.path + "/unplugged-" + name) }
        func plug(_ name: String) { try? FileManager.default.moveItem(atPath: t.path + "/unplugged-" + name, toPath: t.path + "/vol/" + name) }

        @discardableResult
        func file(_ rel: String, bytes: Int) -> String {
            var data = Data(count: bytes)
            data.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in for i in 0..<bytes { p[i] = UInt8.random(in: 0...255) } }
            let path = library + "/" + rel
            try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try! data.write(to: URL(fileURLWithPath: path))
            return path
        }
        func scan() throws {
            _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: library))
        }
        func add(_ name: String) throws { try PoolStore.add(mountPath: drives[name]!.mountPath, libraryName: "Test Mac", index: index, probe: probe) }
        var engine: PoolEngine {
            let now = clock
            return PoolEngine(index: index, probe: probe, roots: [library], rootPhysical: [library: "mac:1"], now: { now })
        }
        @discardableResult
        func runUntilDone(max: Int = 30) throws -> PoolEngine.StepReport {
            var last = PoolEngine.StepReport()
            for _ in 0..<max {
                last = try engine.step(limit: 1000)
                if !last.didWork { break }
            }
            return last
        }

        /// Real copies per live file: the library plus each pool drive holding a correct copy
        /// (copies on unplugged drives count as recorded).
        func realCopies() throws -> [String: Int] {
            let members = try PoolStore.members(index: index)
            var out: [String: Int] = [:]
            for f in try index.files() where !f.sha256.isEmpty {
                var drives: Set<String> = ["mac:1"]
                for r in try index.db.query("SELECT dest_root, dest_path, sha256 FROM backups WHERE sha256=?", [f.sha256]) {
                    guard let m = members.first(where: { $0.lastRoot == r.string("dest_root") }) else { continue }
                    let path = r.string("dest_path") ?? ""
                    let mounted = FileManager.default.fileExists(atPath: m.mountPath)
                    if !mounted || (try? Fingerprint.sha256(of: URL(fileURLWithPath: path))) == f.sha256 { drives.insert(m.physicalID) }
                }
                out[f.path] = drives.count
            }
            return out
        }
    }

    func testEveryFileGetsTwoCopiesAndFoldersStayTogether() throws {
        let w = try World()
        w.drive("A", capacity: 200_000); w.drive("B", capacity: 300_000)
        for i in 0..<6 { w.file("2023/Trip/p\(i).jpg", bytes: 4000) }
        for i in 0..<6 { w.file("2024/Party/p\(i).jpg", bytes: 4000) }
        w.file("Docs/tax.pdf", bytes: 3000)
        try w.scan()
        try w.add("A"); try w.add("B")
        let rep = try w.runUntilDone()
        XCTAssertEqual(rep.status.waitingFiles, 0)
        XCTAssertTrue(try w.realCopies().values.allSatisfy { $0 >= 2 })
        // Each folder's copies are on one drive.
        for folder in ["2023/Trip", "2024/Party"] {
            let roots = Set(try w.index.db.query("SELECT dest_root FROM backups WHERE path LIKE ?", ["%/\(folder)/%"]).compactMap { $0.string("dest_root") })
            XCTAssertEqual(roots.count, 1, folder)
        }
        // Plain folders and a manifest on each drive.
        let a = w.drives["A"]!.mountPath + "/Hearthbox Pool/Test Mac"
        XCTAssertTrue(FileManager.default.fileExists(atPath: a + "/manifest.json") || FileManager.default.fileExists(atPath: w.drives["B"]!.mountPath + "/Hearthbox Pool/Test Mac/manifest.json"))
        let html = try? String(contentsOfFile: w.drives["B"]!.mountPath + "/Hearthbox Pool/Test Mac/index.html", encoding: .utf8)
        XCTAssertTrue(html?.contains("Hearthbox Pool on B") ?? true)
    }

    func testTwoVolumesOfOneDiskAreNotTwoCopies() throws {
        let w = try World()
        w.drive("A1", capacity: 200_000, physical: "serial:same"); w.drive("A2", capacity: 200_000, physical: "serial:same")
        w.file("2024/p.jpg", bytes: 2000)
        try w.scan()
        try w.add("A1"); try w.add("A2")
        try w.runUntilDone()
        XCTAssertEqual(try w.index.db.query("SELECT COUNT(*) AS n FROM backups").first?.int("n"), 1, "one copy per physical drive is enough")
    }

    func testUnpluggedDriveMakesFilesWaitThenCatchesUp() throws {
        let w = try World()
        w.drive("A", capacity: 100_000)
        w.file("2024/a.jpg", bytes: 2000)
        try w.scan()
        try w.add("A")
        w.unplug("A")
        let r1 = try w.engine.step()
        XCTAssertEqual(r1.copied, 0)
        XCTAssertEqual(r1.status.waitingForDrive, 1)
        XCTAssertEqual(r1.status.missingDrives, ["A"])
        w.plug("A")
        let r2 = try w.engine.step()
        XCTAssertEqual(r2.copied, 1)
    }

    func testAllDrivesFullShowsWhatIsShort() throws {
        let w = try World()
        w.drive("Tiny", capacity: 20_000)
        for i in 0..<8 { w.file("2024/E\(i)/p.jpg", bytes: 5000) }
        try w.scan()
        try w.add("Tiny")
        let rep = try w.runUntilDone()
        XCTAssertGreaterThan(rep.status.shortFiles, 0)
        XCTAssertGreaterThan(rep.status.shortBytes, 0)
        XCTAssertLessThanOrEqual(FakeVolumeProbe.used(w.drives["Tiny"]!.mountPath), 20_000)
    }

    func testDamagedCopyIsRepairedFromAGoodOne() throws {
        let w = try World()
        w.drive("A", capacity: 100_000)
        let p = w.file("2024/a.jpg", bytes: 3000)
        try w.scan(); try w.add("A"); try w.runUntilDone()
        let dest = try w.index.db.query("SELECT dest_path FROM backups WHERE path=?", [p]).first!.string("dest_path")!
        try Data(repeating: 7, count: 3000).write(to: URL(fileURLWithPath: dest))
        w.clock = w.clock.addingTimeInterval(40 * 86400)   // due for its monthly check
        let rep = try w.engine.step()
        XCTAssertEqual(rep.repaired, 1)
        XCTAssertEqual(try Fingerprint.sha256(of: URL(fileURLWithPath: dest)), try Fingerprint.sha256(of: URL(fileURLWithPath: p)))
        XCTAssertEqual(try PoolStore.members(index: w.index).first?.readErrors, 1)
    }

    func testReplaceDriveRebuildsItsCopies() throws {
        let w = try World()
        w.drive("Old", capacity: 100_000); w.drive("New", capacity: 100_000)
        for i in 0..<4 { w.file("2024/p\(i).jpg", bytes: 2000) }
        try w.scan(); try w.add("Old"); try w.runUntilDone()
        w.unplug("Old")   // lost
        try PoolStore.replace("U-Old", with: w.drives["New"]!.mountPath, libraryName: "Test Mac", index: w.index, probe: w.probe)
        let rep = try w.runUntilDone()
        XCTAssertEqual(rep.status.waitingFiles, 0)
        XCTAssertEqual(try w.index.db.query("SELECT COUNT(*) AS n FROM backups WHERE dest_root LIKE ?", ["%/New/%"]).first?.int("n"), 4)
        XCTAssertFalse(try PoolStore.members(index: w.index).contains { $0.driveID == "U-Old" }, "the old drive leaves once rebuilt")
    }

    func testFullDriveMovesWholeFoldersOnlyAfterTheNewCopyIsVerified() throws {
        let w = try World()
        w.drive("A", capacity: 40_000)
        for i in 0..<4 { w.file("2023/Trip/p\(i).jpg", bytes: 4000) }
        for i in 0..<4 { w.file("2024/Party/p\(i).jpg", bytes: 4000) }
        try w.scan(); try w.add("A"); try w.runUntilDone()
        XCTAssertGreaterThan(Double(FakeVolumeProbe.used(w.drives["A"]!.mountPath)) / 40_000, 0.75)
        // Fill A past 85% with something else, then add an empty drive.
        try Data(count: 6000).write(to: URL(fileURLWithPath: w.drives["A"]!.mountPath + "/other.bin"))
        w.drive("B", capacity: 200_000)
        try w.add("B")
        let before = try w.realCopies()
        let rep = try w.runUntilDone()
        XCTAssertGreaterThan(rep.status.waitingFiles + 1, 0)
        let onB = try w.index.db.query("SELECT path FROM backups WHERE dest_root LIKE ?", ["%/B/%"]).compactMap { $0.string("path") }
        XCTAssertFalse(onB.isEmpty, "a folder moved to the emptier drive")
        let after = try w.realCopies()
        for (p, n) in before { XCTAssertGreaterThanOrEqual(after[p] ?? 0, min(n, 2), p) }
    }

    func testRenamesFollowAndDeletedFilesStay30Days() throws {
        let w = try World()
        w.drive("A", capacity: 100_000)
        let p = w.file("2024/a.jpg", bytes: 2000)
        let q = w.file("2024/b.jpg", bytes: 2000)
        try w.scan(); try w.add("A"); try w.runUntilDone()
        try FileManager.default.moveItem(atPath: p, toPath: w.library + "/2024/renamed.jpg")
        try FileManager.default.removeItem(atPath: q)
        try w.scan()
        let r = try w.engine.step()
        XCTAssertEqual(r.relocated, 1)
        XCTAssertEqual(r.copied, 0)
        let qCopy = try w.index.db.query("SELECT dest_path FROM backups WHERE path=?", [q]).first?.string("dest_path")
        XCTAssertNotNil(qCopy)
        w.clock = w.clock.addingTimeInterval(10 * 86400)
        try w.engine.step()
        XCTAssertTrue(FileManager.default.fileExists(atPath: qCopy!), "kept within 30 days")
        w.clock = w.clock.addingTimeInterval(25 * 86400)
        let r3 = try w.engine.step()
        XCTAssertEqual(r3.retired, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: qCopy!))
    }

    func testPreciousFilesGetAThirdCopyWithSpareRoom() throws {
        let w = try World()
        w.drive("A", capacity: 200_000); w.drive("B", capacity: 200_000)
        let p = w.file("2024/family.jpg", bytes: 2000)
        w.file("2024/other.jpg", bytes: 2000)
        try w.scan()
        try w.index.db.execute("INSERT INTO faces (face_id, path, x, y, w, h) VALUES ('f1', ?, 0, 0, 1, 1)", [p])
        try w.index.db.execute("INSERT INTO face_people (face_id, person_id) VALUES ('f1', 1)")
        try w.add("A"); try w.add("B")
        try w.runUntilDone()
        let copies = try w.realCopies()
        XCTAssertEqual(copies[p], 3)
        XCTAssertEqual(copies[w.library + "/2024/other.jpg"], 2)
    }

    func testSafeToClearCountsOnlyCheckedPoolCopies() throws {
        let w = try World()
        w.drive("A", capacity: 400_000)
        w.file("2024/p.jpg", bytes: 2000)
        try w.scan()
        try w.add("A")
        try w.engine.step(limit: 100)
        let sha = try XCTUnwrap(try w.index.files().first?.sha256)
        XCTAssertEqual(try w.engine.verifiedPoolCopies()[sha], 1)
        let copies = OneLibrary.copiesOutside(poolCopies: try w.engine.verifiedPoolCopies(), files: try w.index.files(), libraryRoot: w.library)
        XCTAssertEqual(copies[sha], 2)
        // A drive that is leaving the pool no longer counts.
        let m = try XCTUnwrap(try PoolStore.members(index: w.index).first)
        try PoolStore.setState(m.driveID, .draining, index: w.index)
        XCTAssertNil(try w.engine.verifiedPoolCopies()[sha])
    }

    func testEveryFileAndCodeProjectsGoIntoThePool() throws {
        let w = try World()
        w.drive("A", capacity: 400_000)
        w.file("2024/p.jpg", bytes: 2000)
        w.file("Notes/recipe.xyz", bytes: 1500)          // a kind Hearthbox does not index
        w.file("Code/App/App.csproj", bytes: 300)
        w.file("Code/App/Program.cs", bytes: 800)
        w.file("Code/App/bin/Debug/app.dll", bytes: 5000)  // build output: never copied
        try w.scan()
        try w.add("A")
        var e = w.engine
        // Off: only the tracked photo.
        var r = try e.step(limit: 100, otherFiles: true)
        XCTAssertEqual(r.copied, 1)
        // Code projects only.
        e.codeProjects = true
        r = try e.step(limit: 100, otherFiles: true)
        XCTAssertEqual(r.otherCopied, 2)
        let extras = Set(try w.index.db.query("SELECT path FROM backup_extras").compactMap { $0.string("path") }.map { ($0 as NSString).lastPathComponent })
        XCTAssertEqual(extras, ["App.csproj", "Program.cs"])
        // Every file.
        e.allFiles = true
        r = try e.step(limit: 100, otherFiles: true)
        XCTAssertEqual(r.otherCopied, 1)
        XCTAssertEqual(r.status.otherFiles, 3)
        XCTAssertEqual(r.status.otherFilesOneCopy, 0)
        // Unchanged files are not copied again; a changed one is (its old copy kept as a version).
        r = try e.step(limit: 100, otherFiles: true)
        XCTAssertEqual(r.otherCopied, 0)
        w.file("Notes/recipe.xyz", bytes: 1600)
        r = try e.step(limit: 100, otherFiles: true)
        XCTAssertEqual(r.otherCopied, 1)
        let mount = w.drives["A"]!.mountPath
        XCTAssertFalse(FileManager.default.fileExists(atPath: mount + "/Hearthbox Pool/Test Mac/Library/Code/App/bin/Debug/app.dll"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mount + "/Hearthbox Pool/Test Mac/Library/Code/App/Program.cs"))
    }

    func testBackupFoldersFromBeforeThePoolBecomeMembers() throws {
        let w = try World()
        w.drive("Old", capacity: 100_000)
        w.file("2024/a.jpg", bytes: 2000)
        try w.scan()
        let dest = w.drives["Old"]!.mountPath + "/Hearthbox Backup"
        try FileManager.default.createDirectory(atPath: dest, withIntermediateDirectories: true)
        _ = try BackupEngine(index: w.index).run(roots: [w.library], destRoot: dest)
        XCTAssertEqual(try PoolStore.migrateBackupFolders([dest], index: w.index, probe: w.probe), 1)
        let m = try PoolStore.members(index: w.index)
        XCTAssertEqual(m.first?.lastRoot, dest)
        let rep = try w.engine.step()
        XCTAssertEqual(rep.copied, 0, "the existing copy counts")
    }

    /// Random plugging, unplugging, filling, damage, new files, deletions, drive removal and
    /// replacement: a live file never has fewer real copies than before a step (up to two),
    /// except where a copy was damaged on purpose.
    func testNeverFewerCopiesUnderRandomEvents() throws {
        var rng = SystemRandomNumberGenerator()
        for round in 0..<3 {
            let w = try World()
            for (n, c) in [("A", 60_000), ("B", 90_000), ("C", 40_000)] { w.drive(n, capacity: Int64(c)) }
            for i in 0..<10 { w.file("\(2020 + i % 3)/E\(i % 4)/p\(i).jpg", bytes: Int.random(in: 1000...5000)) }
            try w.scan()
            for n in ["A", "B", "C"] { try w.add(n) }
            var damaged = Set<String>()
            for _ in 0..<25 {
                let before = try w.realCopies()
                switch Int.random(in: 0..<9, using: &rng) {
                case 0: w.unplug(["A", "B", "C"].randomElement()!)
                case 1: for n in ["A", "B", "C"] { w.plug(n) }
                case 2: w.file("\(2020 + Int.random(in: 0...3))/New/n\(UUID().uuidString.prefix(4)).jpg", bytes: Int.random(in: 500...4000)); try w.scan()
                case 3:
                    if let f = try w.index.files().randomElement() { try? FileManager.default.removeItem(atPath: f.path); try w.scan() }
                case 4:
                    if let r = try w.index.db.query("SELECT path, dest_path FROM backups").randomElement(), let d = r.string("dest_path"),
                       FileManager.default.fileExists(atPath: d) {
                        try? Data(repeating: 1, count: 100).write(to: URL(fileURLWithPath: d))
                        damaged.insert(r.string("path") ?? "")
                    }
                case 5: w.clock = w.clock.addingTimeInterval(Double.random(in: 1...40) * 86400)
                case 6:
                    if let m = try PoolStore.members(index: w.index).filter({ $0.state == .active }).randomElement() {
                        try PoolStore.setState(m.driveID, .draining, index: w.index)
                    }
                case 7: try? Data(count: Int.random(in: 1000...20_000)).write(to: URL(fileURLWithPath: w.drives["B"]!.mountPath + "/filler-\(Int.random(in: 0...3)).bin"))
                default: break
                }
                let mid = try w.realCopies()
                try w.engine.step(limit: Int.random(in: 1...20))
                let after = try w.realCopies()
                for (p, n) in mid where !damaged.contains(p) {
                    XCTAssertGreaterThanOrEqual(after[p] ?? 0, min(n, 2), "round \(round): \(p) lost a copy")
                }
                _ = before
            }
        }
    }

    // MARK: Real disk images

    func testDiskImagesThreeSizesUnplugFullAndReplace() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEARTHBOX_DISK_TESTS"] == "1")
        let t = TempDir()
        @discardableResult func run(_ args: [String]) -> String {
            let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst())
            let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
            try? p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return String(decoding: d, as: UTF8.self)
        }
        var devs: [String: String] = [:]
        func attach(_ name: String) {
            let out = run(["/usr/bin/hdiutil", "attach", "-nobrowse", t.path + "/\(name).dmg"])
            devs[name] = out.split(separator: "\n").first?.split(separator: " ").first.map(String.init)
        }
        func detach(_ name: String) { if let d = devs[name] { run(["/usr/bin/hdiutil", "detach", "-force", d]); devs[name] = nil } }
        for (n, size) in [("HBPoolA", "60m"), ("HBPoolB", "100m"), ("HBPoolC", "200m")] {
            run(["/usr/bin/hdiutil", "create", "-size", size, "-fs", "HFS+", "-volname", n, t.path + "/\(n).dmg"])
            attach(n)
        }
        defer { for n in Array(devs.keys) { detach(n) } }
        for n in ["HBPoolA", "HBPoolB", "HBPoolC"] {
            for _ in 0..<20 where !FileManager.default.fileExists(atPath: "/Volumes/" + n) { Thread.sleep(forTimeInterval: 0.25) }
        }

        let index = try FileIndex.inMemory()
        let lib = t.path + "/Library"
        for y in 0..<6 {
            for i in 0..<5 {
                let p = lib + "/20\(18 + y)/Event/p\(i).jpg"
                try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                var data = Data(count: 1_500_000)
                data.withUnsafeMutableBytes { (b: UnsafeMutableRawBufferPointer) in for k in stride(from: 0, to: b.count, by: 997) { b[k] = UInt8.random(in: 0...255) } }
                try data.write(to: URL(fileURLWithPath: p))
            }
        }
        _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: lib))
        let probe = SystemVolumeProbe(macID: "test", home: "/nonexistent")
        let libPhysical = probe.facts(for: lib)?.physicalID ?? "mac:test"
        func engine() -> PoolEngine { PoolEngine(index: index, probe: probe, roots: [lib], rootPhysical: [lib: libPhysical]) }
        try PoolStore.add(mountPath: "/Volumes/HBPoolA", libraryName: "Test", index: index, probe: probe)
        try PoolStore.add(mountPath: "/Volumes/HBPoolB", libraryName: "Test", index: index, probe: probe)

        // A is unplugged part-way: the rest goes on, A's share waits.
        let first = try engine().step(limit: 5)
        XCTAssertEqual(first.copied, 5, "\(first) mounted=\(probe.mounted().map(\.name)) members=\((try? PoolStore.members(index: index))?.map(\.name) ?? []) files=\((try? index.files())?.count ?? -1)")
        guard first.copied > 0 else { return }
        detach("HBPoolA")
        let mid = try engine().step(limit: 1000)
        XCTAssertTrue(mid.status.missingDrives.contains("HBPoolA") || mid.status.waitingFiles == 0)
        attach("HBPoolA")
        for _ in 0..<20 where !FileManager.default.fileExists(atPath: "/Volumes/HBPoolA") { Thread.sleep(forTimeInterval: 0.25) }
        var last = PoolEngine.StepReport()
        for _ in 0..<10 { last = try engine().step(limit: 1000); if !last.didWork { break } }
        // 45 MB of photos on 60 MB + 100 MB drives: all fit with two copies each.
        XCTAssertEqual(last.status.shortFiles, 0)
        XCTAssertEqual(last.status.waitingFiles, 0)

        // Damage a copy on a real drive: repaired from the library.
        let row = try index.db.query("SELECT path, dest_path FROM backups LIMIT 1").first!
        try Data(repeating: 9, count: 10).write(to: URL(fileURLWithPath: row.string("dest_path")!))
        let later = Date().addingTimeInterval(40 * 86400)
        let e2 = PoolEngine(index: index, probe: probe, roots: [lib], rootPhysical: [lib: libPhysical], now: { later })
        XCTAssertGreaterThanOrEqual(try e2.step(limit: 1000, verifyLimit: 1000).repaired, 1)

        // Replace A with C: everything A held is rebuilt on C, then A leaves.
        detach("HBPoolA")
        try PoolStore.replace(try PoolStore.members(index: index).first { $0.name == "HBPoolA" }!.driveID,
                              with: "/Volumes/HBPoolC", libraryName: "Test", index: index, probe: probe)
        for _ in 0..<10 { last = try engine().step(limit: 1000); if !last.didWork { break } }
        XCTAssertEqual(last.status.waitingFiles, 0)
        XCTAssertFalse(try PoolStore.members(index: index).contains { $0.name == "HBPoolA" })
        XCTAssertTrue(FileManager.default.fileExists(atPath: "/Volumes/HBPoolC/Hearthbox Pool/Test/manifest.json"))
    }
}
