import XCTest
@testable import OrganizerCore

/// Step 7: the heavy background work runs once per content, on the library's copy.
final class ProcessOnceTests: XCTestCase {
    func testOnlyOneCopyOfEachContentIsQueued() throws {
        let t = TempDir()
        let index = try FileIndex.inMemory()
        func write(_ p: String, _ s: String) throws {
            try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(s.utf8).write(to: URL(fileURLWithPath: p))
        }
        let lib = t.path + "/Library/Photos", old = t.path + "/Old"
        try write(lib + "/Goa trip/a.jpg", "photo a")
        try write(old + "/Goa/a.jpg", "photo a")
        try write(old + "/DCIM/a copy.jpg", "photo a")
        try write(old + "/b.jpg", "photo b")
        try write(old + "/DCIM/b.jpg", "photo b")
        try write(old + "/c.jpg", "photo c")
        try write(old + "/Docs/x.pdf", "%PDF x")
        try write(lib + "/../Documents/x.pdf", "%PDF x")
        for r in [lib, old, t.path + "/Library/Documents"] { _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: r)) }
        let roots = [lib, t.path + "/Library/Documents"]
        let photosBefore = try FaceStore(index: index).pendingCount()
        XCTAssertEqual(photosBefore, 6, "before step 7 every copy is queued")
        let skipped = try ProcessOnce.refresh(index, libraryRoots: roots)
        XCTAssertEqual(skipped, 4)
        let skip = try ProcessOnce.skipped(index)
        XCTAssertFalse(skip.contains(lib + "/Goa trip/a.jpg"), "the library copy is the one processed")
        XCTAssertTrue(skip.contains(old + "/Goa/a.jpg"))
        XCTAssertTrue(skip.contains(old + "/DCIM/b.jpg"), "outside the library, the named-folder copy is kept")
        XCTAssertFalse(skip.contains(old + "/b.jpg"))
        XCTAssertTrue(skip.contains(old + "/Docs/x.pdf"))
        XCTAssertEqual(try FaceStore(index: index).pendingCount(), 3)
        XCTAssertEqual(try FaceStore(index: index).photosNeedingFaces(limit: 10).count, 3)
        XCTAssertEqual(try PhotoContentStore(index: index).pendingCount(), 3)
        XCTAssertEqual(try DocumentTextStore(index: index).pendingCount(), 1)
        XCTAssertEqual(try index.pendingAnalysisCount(), 1)
        XCTAssertEqual(index.schemaVersion, 15)
    }
}

final class WeeklySummaryTests: XCTestCase {
    func testWeeklyLine() throws {
        let t = TempDir()
        let index = try FileIndex.inMemory()
        for i in 0..<3 {
            try Data("f\(i)".utf8).write(to: URL(fileURLWithPath: t.path + "/f\(i).jpg"))
        }
        _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: t.path))
        let w = try WeeklySummary.make(index)
        XCTAssertEqual(w.newFiles, 3)
        XCTAssertEqual(w.line, "This week: 3 new files")
        XCTAssertEqual(try WeeklySummary.make(index, now: Date().addingTimeInterval(30 * 86_400)).line, "This week: no new files")
    }
}

final class SidebarPlacesTests: XCTestCase {
    func testEveryScreenIsInOnePlace() {
        for item in SidebarItem.allCases where item != .search {
            let holders = Place.allCases.filter { $0.chips().contains(item) }
            XCTAssertEqual(holders, [item.place], "\(item)")
        }
        XCTAssertEqual(Place.allCases.count, 4)
        XCTAssertFalse(Place.photos.chips(showPeople: false).contains(.people))
        XCTAssertEqual(SidebarItem.search.place, .home)
    }
}
