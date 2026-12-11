import XCTest
@testable import OrganizerCore

final class DrivesTests: XCTestCase {
    let mac = VolumeFacts(volumeUUID: "mac:1", name: "This Mac", mountPath: "/", physicalID: "mac:1", capacity: 1000, free: 200, isInternal: true)
    let ssd = VolumeFacts(volumeUUID: "U-SSD", name: "SSD", mountPath: "/Volumes/SSD", physicalID: "serial:A", capacity: 2000, free: 900)
    let disk1a = VolumeFacts(volumeUUID: "U-1A", name: "One A", mountPath: "/Volumes/OneA", physicalID: "serial:B")
    let disk1b = VolumeFacts(volumeUUID: "U-1B", name: "One B", mountPath: "/Volumes/OneB", physicalID: "serial:B")

    func add(_ index: FileIndex, _ path: String, root: String, sha: String, kind: String = "photo") throws {
        try index.db.execute("INSERT INTO files (path, root, size, modified, sha256, kind, seen) VALUES (?,?,?,?,?,?,?)",
                             [path, root, 100, Date(), sha, kind, Date()])
    }
    func backup(_ index: FileIndex, _ path: String, dest: String, sha: String) throws {
        try index.db.execute("INSERT INTO backups (path, dest_root, dest_path, sha256, copied_at, verified_at) VALUES (?,?,?,?,?,?)",
                             [path, dest, dest + "/x", sha, Date(), Date()])
    }

    func testDrivesAndDriveRelativeLocations() throws {
        let index = try FileIndex.inMemory()
        let probe = FakeVolumeProbe([mac, ssd, disk1a, disk1b])
        try DriveStore.refresh(index: index, sources: ["/Users/a/Pictures"], libraryPath: "/Volumes/SSD/Library",
                               backups: ["/Volumes/OneA/Hearthbox Backup", "/Volumes/OneB/Copy"], probe: probe)
        let drives = try DriveStore.all(index: index)
        XCTAssertEqual(Set(drives.map(\.id)), ["mac:1", "U-SSD", "U-1A", "U-1B"])
        XCTAssertEqual(drives.first { $0.id == "U-SSD" }?.role, .library)
        XCTAssertEqual(drives.first { $0.id == "U-1A" }?.role, .pool)
        XCTAssertEqual(drives.first { $0.id == "mac:1" }?.role, .source)
        XCTAssertEqual(try DriveStore.location(of: "/Volumes/OneA/Hearthbox Backup", index: index)?.rel, "/Hearthbox Backup")
        XCTAssertEqual(try DriveStore.location(of: "/Volumes/OneA/Hearthbox Backup", index: index)?.driveID, "U-1A")
        // Unplugged later: the record stays.
        try DriveStore.refresh(index: index, sources: [], libraryPath: nil, backups: [], probe: FakeVolumeProbe([]))
        XCTAssertEqual(try DriveStore.all(index: index).count, 4)
    }

    func testCopiesCountPhysicalDrivesNotVolumes() throws {
        let index = try FileIndex.inMemory()
        let probe = FakeVolumeProbe([mac, ssd, disk1a, disk1b])
        try DriveStore.refresh(index: index, sources: ["/Users/a/Pictures"], libraryPath: nil,
                               backups: ["/Volumes/SSD/Backup", "/Volumes/OneA/B", "/Volumes/OneB/B"], probe: probe)
        try add(index, "/Users/a/Pictures/1.jpg", root: "/Users/a/Pictures", sha: "s1")   // backed up to SSD: 2 copies
        try add(index, "/Users/a/Pictures/2.jpg", root: "/Users/a/Pictures", sha: "s2")   // two volumes of one disk: still 1 + 1 = 2
        try add(index, "/Users/a/Pictures/3.jpg", root: "/Users/a/Pictures", sha: "s3")   // no backup: 1 copy
        try add(index, "/Users/a/Pictures/d.pdf", root: "/Users/a/Pictures", sha: "s4", kind: "document")
        try backup(index, "/Users/a/Pictures/1.jpg", dest: "/Volumes/SSD/Backup", sha: "s1")
        try backup(index, "/Users/a/Pictures/2.jpg", dest: "/Volumes/OneA/B", sha: "s2")
        try backup(index, "/Users/a/Pictures/2.jpg", dest: "/Volumes/OneB/B", sha: "s2")
        // An old backup of different content does not count.
        try backup(index, "/Users/a/Pictures/d.pdf", dest: "/Volumes/SSD/Backup", sha: "old")
        let rep = try Protection.report(index: index, physical: try DriveStore.physicalByLocation(index: index))
        XCTAssertEqual(rep.total, 4)
        XCTAssertEqual(rep.oneCopy, 2)
        XCTAssertEqual(rep.groups[.photos]?.oneCopy, 1)
        XCTAssertEqual(rep.groups[.documents]?.oneCopy, 1)
        XCTAssertEqual(rep.oneCopyFolders.first?.path, "/Users/a/Pictures")
        XCTAssertEqual(rep.oneCopyFolders.first?.files, 2)
        XCTAssertEqual(rep.headline, "2 of 4 files have only one copy")
    }

    func testSameContentOnAnotherDriveCountsAndBackupOnSameDiskDoesNot() throws {
        let index = try FileIndex.inMemory()
        let probe = FakeVolumeProbe([mac, ssd, disk1a])
        try DriveStore.refresh(index: index, sources: ["/Users/a/Pictures", "/Volumes/SSD/Photos"], libraryPath: nil,
                               backups: ["/Users/a/Backup"], probe: probe)
        try add(index, "/Users/a/Pictures/1.jpg", root: "/Users/a/Pictures", sha: "s1")
        try add(index, "/Volumes/SSD/Photos/1 copy.jpg", root: "/Volumes/SSD/Photos", sha: "s1")
        try add(index, "/Users/a/Pictures/2.jpg", root: "/Users/a/Pictures", sha: "s2")
        try backup(index, "/Users/a/Pictures/2.jpg", dest: "/Users/a/Backup", sha: "s2")   // same Mac disk
        let rep = try Protection.report(index: index, physical: try DriveStore.physicalByLocation(index: index))
        XCTAssertEqual(rep.oneCopy, 1)
        XCTAssertEqual(rep.headline, "1 other photos have only one copy")
    }

    func testCloudFoldersCountAsTheirService() {
        XCTAssertEqual(SystemVolumeProbe.cloudService(for: "/Users/a/Library/Mobile Documents/com~apple~CloudDocs/Backup", home: "/Users/a"), "iCloud Drive")
        XCTAssertEqual(SystemVolumeProbe.cloudService(for: "/Users/a/Library/CloudStorage/GoogleDrive-me@x.com/My Drive", home: "/Users/a"), "GoogleDrive")
        XCTAssertNil(SystemVolumeProbe.cloudService(for: "/Users/a/Pictures", home: "/Users/a"))
    }

    func testMacIDIsStable() {
        let t = TempDir()
        let a = MacID.current(in: t.url)
        XCTAssertEqual(a, MacID.current(in: t.url))
        XCTAssertEqual(UUID(uuidString: a)?.uuidString, a)
    }

    /// Real disk images: two partitions of one image are one physical drive; another image is another.
    /// Set HEARTHBOX_DISK_TESTS=1 to run (it makes, mounts and ejects two 200 MB disk images).
    func testDiskImagesPhysicalIdentity() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEARTHBOX_DISK_TESTS"] == "1")
        let t = TempDir()
        @discardableResult func run(_ args: [String]) -> String {
            let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst())
            let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
            try? p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return String(decoding: d, as: UTF8.self)
        }
        let a = t.path + "/a.dmg", b = t.path + "/b.dmg"
        run(["/usr/bin/hdiutil", "create", "-size", "200m", "-layout", "NONE", a])
        run(["/usr/bin/hdiutil", "create", "-size", "200m", "-fs", "ExFAT", "-volname", "HBTestB", b])
        let devA = run(["/usr/bin/hdiutil", "attach", "-nomount", a]).split(separator: " ").first.map(String.init) ?? ""
        let devB = run(["/usr/bin/hdiutil", "attach", "-nobrowse", b]).split(separator: " ").first.map(String.init) ?? ""
        defer {
            for d in [devA, devB] where d.hasPrefix("/dev/disk") { run(["/usr/bin/hdiutil", "detach", "-force", d]) }
        }
        XCTAssertTrue(devA.hasPrefix("/dev/disk"))
        // Two file systems: exFAT volume ids come from the format time, so two exFAT partitions made in
        // the same second can share one.
        run(["/usr/sbin/diskutil", "partitionDisk", devA, "GPT", "ExFAT", "HBTestA1", "90M", "JHFS+", "HBTestA2", "R"])
        for _ in 0..<20 where !FileManager.default.fileExists(atPath: "/Volumes/HBTestA2") { Thread.sleep(forTimeInterval: 0.25) }
        let probe = SystemVolumeProbe(macID: "test", home: "/nonexistent")
        let a1 = probe.facts(for: "/Volumes/HBTestA1"), a2 = probe.facts(for: "/Volumes/HBTestA2"), bb = probe.facts(for: "/Volumes/HBTestB")
        XCTAssertNotNil(a1); XCTAssertNotNil(a2); XCTAssertNotNil(bb)
        XCTAssertNotEqual(a1?.volumeUUID, a2?.volumeUUID)
        XCTAssertEqual(a1?.physicalID, a2?.physicalID, "two partitions of one disk are one drive")
        XCTAssertNotEqual(a1?.physicalID, bb?.physicalID)
        XCTAssertEqual(a1?.isInternal, false)
        XCTAssertGreaterThan(a1?.capacity ?? 0, 0)
    }
}
