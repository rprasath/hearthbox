import XCTest
@testable import OrganizerCore

final class DataFolderTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("datafolder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    func testOldOrganizerFolderMovesOverOnce() throws {
        let old = base.appendingPathComponent("Organizer")
        try FileManager.default.createDirectory(at: old.appendingPathComponent("Thumbnails/ab"), withIntermediateDirectories: true)
        try Data("index".utf8).write(to: old.appendingPathComponent("index.sqlite"))
        try Data("{}".utf8).write(to: old.appendingPathComponent("config.json"))
        try Data("jpg".utf8).write(to: old.appendingPathComponent("Thumbnails/ab/x.jpg"))

        let dir = DataFolder.prepare(in: base)
        XCTAssertEqual(dir.lastPathComponent, "Hearthbox")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "moved, not copied")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("index.sqlite"), encoding: .utf8), "index")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Thumbnails/ab/x.jpg").path))

        // Later launches leave everything alone, even if an old folder turns up again.
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("other".utf8).write(to: old.appendingPathComponent("index.sqlite"))
        DataFolder.prepare(in: base)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("index.sqlite"), encoding: .utf8), "index")
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
    }

    func testFreshInstallMovesNothing() {
        let dir = DataFolder.prepare(in: base)
        XCTAssertEqual(dir, base.appendingPathComponent("Hearthbox", isDirectory: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent("Organizer").path))
    }
}
