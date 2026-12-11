import XCTest
@testable import OrganizerCore

/// 1.1.1: what the screens ask for never runs a subprocess, scans write in batches and stop
/// cleanly, and a full disk is a message rather than a crash.
final class ResponsivenessTests: XCTestCase {
    func testVolumeFactsRunNoSubprocess() {
        let before = ProcessGuard.runs
        let probe = SystemVolumeProbe()
        _ = probe.facts(for: "/")
        _ = probe.facts(for: NSTemporaryDirectory())
        _ = probe.mounted()
        _ = SystemVolumeProbe.physicalDiskID(mountPath: "/", volumeUUID: "x")
        XCTAssertEqual(ProcessGuard.runs, before, "drive facts must not start diskutil (it ran inside a screen update in 1.1.0)")
    }

    func testScanWritesInBatchesAndCanStop() throws {
        let t = TempDir()
        for d in 0..<5 {
            for i in 0..<300 { try Data("doc \(d) \(i)".utf8).write(to: URL(fileURLWithPath: t.path + "/d\(d)/f\(i).txt").creatingParent()) }
        }
        // An unreadable folder and a symlink loop are skipped without trouble.
        try FileManager.default.createDirectory(atPath: t.path + "/locked/inner", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: t.path + "/locked/inner/secret.txt"))
        chmod(t.path + "/locked", 0o000)
        defer { chmod(t.path + "/locked", 0o755) }
        try FileManager.default.createSymbolicLink(atPath: t.path + "/d0/loop", withDestinationPath: t.path)
        let index = try FileIndex.inMemory()
        var updates = 0
        let r = try Scanner(index: index).scan(root: URL(fileURLWithPath: t.path), progress: { _ in updates += 1 })
        XCTAssertEqual(r.added, 1500)
        XCTAssertNil(r.stopped)
        XCTAssertEqual(try index.count(), 1500)
        XCTAssertLessThan(updates, 40, "progress is throttled")

        // Stopped half way: what was found is kept, nothing is removed, the next scan carries on.
        let index2 = try FileIndex.inMemory()
        let seen = Counter()
        let part = try Scanner(index: index2).scan(root: URL(fileURLWithPath: t.path), isCancelled: { seen.next() > 700 })
        XCTAssertGreaterThan(part.added, 0)
        XCTAssertLessThan(part.added, 1500)
        XCTAssertEqual(try index2.count(), part.added, "the batch found before stopping is saved")
        let rest = try Scanner(index: index2).scan(root: URL(fileURLWithPath: t.path))
        XCTAssertEqual(try index2.count(), 1500)
        XCTAssertEqual(rest.unchanged, part.added)
    }

    func testLibraryCopyStopsWhenTheDriveIsFull() throws {
        let t = TempDir()
        var plan: [OneLibrary.PlannedCopy] = []
        for i in 0..<4 {
            let from = t.path + "/src/f\(i).txt"
            try Data(repeating: 1, count: 1000).write(to: URL(fileURLWithPath: from).creatingParent())
            plan.append(OneLibrary.PlannedCopy(from: from, to: t.path + "/lib/f\(i).txt", sha: ""))
        }
        let index = try FileIndex.inMemory()
        // Room for two files above the margin, then full.
        var left: Int64 = DiskSpace.minimumFree + 2500
        let rep = try OneLibrary.copy(plan, index: index, label: "t", free: { (_: String) -> Int64? in
            defer { left -= 1000 }
            return left
        })
        XCTAssertEqual(rep.copied, 2)
        XCTAssertNotNil(rep.stopped)
        XCTAssertTrue(rep.stopped?.contains("is full") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: t.path + "/lib/f2.txt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: t.path + "/lib/f2.txt.organizer-partial"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.path + "/src/f2.txt"), "originals untouched")
    }

    func testDiskFullErrorsAreRecognised() {
        XCTAssertTrue(isDiskFullError(SQLiteError(message: "database or disk is full", code: 13)))
        XCTAssertTrue(isDiskFullError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))))
        XCTAssertTrue(isDiskFullError(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)))
        XCTAssertFalse(isDiskFullError(SQLiteError(message: "no such table", code: 1)))
        XCTAssertTrue(Scanner.stopReason(SQLiteError(message: "database or disk is full", code: 13)).contains("is full"))
        XCTAssertFalse(DiskSpace.isLow(NSTemporaryDirectory()))
        XCTAssertTrue(DiskSpace.isLow(NSTemporaryDirectory(), needing: Int64.max / 2))
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

extension URL {
    func creatingParent() throws -> URL {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        return self
    }
}
