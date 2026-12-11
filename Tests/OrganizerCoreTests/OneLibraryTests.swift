import XCTest
@testable import OrganizerCore

final class OneLibraryTests: XCTestCase {
    /// A Mac (home), a drive under a fake /Volumes, and a library folder.
    final class World {
        let t = TempDir()
        let index: FileIndex
        var home: String { t.path + "/home" }
        var volumes: String { t.path + "/Volumes" }
        var library: String { home + "/Hearthbox Library" }
        init() throws { index = try FileIndex.inMemory() }
        @discardableResult
        func write(_ path: String, _ content: String) -> String {
            try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try! Data(content.utf8).write(to: URL(fileURLWithPath: path))
            return path
        }
        func scan(_ roots: [String]) throws {
            for r in roots where FileManager.default.fileExists(atPath: r) { _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: r)) }
        }
        var files: [IndexedFile] { (try? index.files()) ?? [] }
        /// Every piece of content → how many places it is in (files on disk).
        func placesPerContent() -> [String: Int] {
            var out: [String: Set<String>] = [:]
            for f in files where FileManager.default.fileExists(atPath: f.path) { out[f.sha256, default: []].insert(f.path) }
            return out.mapValues(\.count)
        }
    }

    func testMeasureCountsUniqueAndCopiesPerPlace() throws {
        let w = try World()
        w.write(w.home + "/Pictures/a.jpg", "photo A")
        w.write(w.home + "/Pictures/b.jpg", "photo B")
        w.write(w.volumes + "/Old Drive/Photos/a copy.jpg", "photo A")
        w.write(w.volumes + "/Old Drive/Photos/c.jpg", "photo C")
        try w.scan([w.home + "/Pictures", w.volumes + "/Old Drive"])
        let m = OneLibrary.measure(w.files, libraryRoot: w.library, home: w.home, libraryFree: 10, poolUsable: 1000, volumes: w.volumes)
        XCTAssertEqual(m.uniqueFiles, 3)
        XCTAssertEqual(m.places.map(\.place.name), ["This Mac", "Old Drive"])
        XCTAssertEqual(m.places[0].uniqueFiles, 1)          // b
        XCTAssertEqual(m.places[1].uniqueFiles, 1)          // c
        XCTAssertEqual(m.places[1].copyBytes, Int64("photo A".utf8.count))
        XCTAssertEqual(m.toCopyFiles, 3)
        XCTAssertEqual(m.libraryShortBytes, m.toCopyBytes - 10)
        XCTAssertEqual(m.poolShortBytes, 0)
    }

    func testCopyBestCopyIntoLibraryThenUndo() throws {
        let w = try World()
        let a = w.write(w.home + "/Pictures/IMG_1.jpg", "same photo")
        w.write(w.home + "/Downloads/IMG_1-WA0001.jpg", "same photo")
        w.write(w.home + "/Pictures/IMG_2.jpg", "other")
        w.write(w.home + "/Pictures/IMG_2.aae", "edits")        // companion of IMG_2
        w.write(w.home + "/Documents/tax.pdf", "%PDF tax")
        try w.scan([w.home + "/Pictures", w.home + "/Downloads", w.home + "/Documents"])
        let before = w.placesPerContent()
        let plan = OneLibrary.plan(w.files, libraryRoot: w.library, photoRoot: w.library + "/Photos", documentRoot: w.library + "/Documents",
                                   layout: .byYear, analyses: [w.home + "/Documents/tax.pdf": ("Taxes", "Prasanna")], home: w.home)
        XCTAssertEqual(plan.count, 4)   // one of the two identical photos, IMG_2 + its .aae, the PDF
        XCTAssertTrue(plan.contains { $0.from == a })
        XCTAssertTrue(plan.contains { $0.to.hasSuffix("/Documents/Prasanna/Taxes/tax.pdf") })
        XCTAssertTrue(plan.contains { $0.from.hasSuffix("IMG_2.aae") && $0.to.hasPrefix(w.library + "/Photos/") })
        let rep = try OneLibrary.copy(plan, index: w.index, label: "Copied 4 files to the library")
        XCTAssertEqual(rep.copied, 4)
        for c in plan { XCTAssertTrue(FileManager.default.fileExists(atPath: c.from)); XCTAssertTrue(FileManager.default.fileExists(atPath: c.to)) }
        try w.scan([w.library])
        // Copy only: nothing is in fewer places.
        for (sha, n) in w.placesPerContent() { XCTAssertGreaterThanOrEqual(n, before[sha] ?? 0) }
        // Planning again finds nothing left to copy.
        XCTAssertTrue(OneLibrary.plan(w.files, libraryRoot: w.library, photoRoot: w.library + "/Photos", documentRoot: w.library + "/Documents",
                                      layout: .byYear, home: w.home).filter { !$0.sha.isEmpty }.isEmpty)
        // Undo takes the copies away (to the Trash); the originals stay.
        XCTAssertEqual(try FileMover(index: w.index).undo(batch: rep.batch), 4)
        for c in plan { XCTAssertTrue(FileManager.default.fileExists(atPath: c.from)); XCTAssertFalse(FileManager.default.fileExists(atPath: c.to)) }
    }

    func testCorruptCopyIsNotKept() throws {
        let w = try World()
        let a = w.write(w.home + "/Pictures/x.jpg", "x")
        try w.scan([w.home + "/Pictures"])
        let bad = OneLibrary.PlannedCopy(from: a, to: w.library + "/Photos/x.jpg", sha: String(repeating: "0", count: 64))
        let rep = try OneLibrary.copy([bad], index: w.index, label: "t")
        XCTAssertEqual(rep.copied, 0)
        XCTAssertEqual(rep.failed, [a])
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.to))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.to + ".organizer-partial"))
    }

    func testSafeToClearNeedsLibraryAndTwoCopies() throws {
        let w = try World()
        w.write(w.volumes + "/Old/2019/a.jpg", "a")
        w.write(w.volumes + "/Old/2019/b.jpg", "b")
        w.write(w.volumes + "/Old/2020/c.jpg", "c")
        w.write(w.library + "/Photos/2019/a.jpg", "a")
        w.write(w.library + "/Photos/2019/b.jpg", "b")
        w.write(w.library + "/Photos/2020/c.jpg", "c")
        try w.scan([w.volumes + "/Old", w.library])
        let sha = Dictionary(w.files.map { (($0.path as NSString).lastPathComponent, $0.sha256) }, uniquingKeysWith: { a, _ in a })
        // c has only the library copy so far: 2020 is not safe; 2019 is.
        var copies = [sha["a.jpg"]!: 2, sha["b.jpg"]!: 2, sha["c.jpg"]!: 1]
        var safe = OneLibrary.safeToClear(w.files, copies: copies, libraryRoot: w.library, home: w.home, volumes: w.volumes)
        XCTAssertEqual(safe.map(\.folder), [w.volumes + "/Old/2019"])
        // Once c has its pool copy, the whole drive folder is safe (listed once, not per subfolder).
        copies[sha["c.jpg"]!] = 2
        safe = OneLibrary.safeToClear(w.files, copies: copies, libraryRoot: w.library, home: w.home, volumes: w.volumes)
        XCTAssertEqual(safe.map(\.folder), [w.volumes + "/Old"])
        let moves = OneLibrary.clearMoves(safe, reviewRoot: w.home + "/Hearthbox Review")
        XCTAssertEqual(moves.count, 3)
        XCTAssertTrue(moves.allSatisfy { $0.to.hasPrefix(w.home + "/Hearthbox Review/In the library/Old/") })
    }

    /// Invariant: whatever mix of copy and clear runs, no content is ever in fewer places than
    /// two, once it was in two (library + its original), and nothing ever disappears entirely.
    func testNoFileIsEverInFewerPlaces() throws {
        for round in 0..<3 {
            let w = try World()
            var rng = SystemRandomNumberGenerator()
            for i in 0..<30 {
                let content = "file \(Int.random(in: 0..<18, using: &rng))"
                let place = [w.home + "/Pictures", w.home + "/Downloads", w.volumes + "/D1", w.volumes + "/D2"].randomElement(using: &rng)!
                w.write(place + "/r\(round)/f\(i).jpg", content)
            }
            let roots = [w.home + "/Pictures", w.home + "/Downloads", w.volumes + "/D1", w.volumes + "/D2"]
            try w.scan(roots)
            let all = Set(w.files.map(\.sha256))
            let plan = OneLibrary.plan(w.files, libraryRoot: w.library, photoRoot: w.library + "/Photos", documentRoot: w.library + "/Documents",
                                       layout: .byYear, home: w.home, volumes: w.volumes)
            _ = try OneLibrary.copy(plan, index: w.index, label: "t")
            try w.scan(roots + [w.library])
            let before = w.placesPerContent()
            // Pretend half the content has its pool copy.
            var copies: [String: Int] = [:]
            for s in all { copies[s] = Bool.random(using: &rng) ? 2 : 1 }
            let safe = OneLibrary.safeToClear(w.files, copies: copies, libraryRoot: w.library, home: w.home, volumes: w.volumes)
            let moves = OneLibrary.clearMoves(safe, reviewRoot: w.home + "/Hearthbox Review")
            _ = try FileMover(index: w.index).apply(moves, label: "clear")
            // Every content is still in the library, and a cleared one was only moved to Review.
            let lib = Set(w.files.filter { $0.path.hasPrefix(w.library + "/") && FileManager.default.fileExists(atPath: $0.path) }.map(\.sha256))
            XCTAssertEqual(lib, all, "round \(round)")
            let after = w.placesPerContent()
            for (s, n) in before { XCTAssertEqual(after[s], n, "a clear only moves to Review") }
            for m in moves { XCTAssertTrue(copies[w.files.first { $0.path == m.to }?.sha256 ?? ""] ?? 0 >= 2) }
        }
    }
}

final class HomeMacTests: XCTestCase {
    func testCompanionSendsNewFilesHomeOnce() throws {
        let t = TempDir()
        let index = try FileIndex.inMemory()
        let pics = t.path + "/MacBook/Pictures", inbox = t.path + "/Home/Inbox"
        try FileManager.default.createDirectory(atPath: pics, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: inbox, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: URL(fileURLWithPath: pics + "/a.jpg"))
        try Data("one".utf8).write(to: URL(fileURLWithPath: pics + "/a copy.jpg"))
        try Data("two".utf8).write(to: URL(fileURLWithPath: pics + "/b.jpg"))
        _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: pics))
        var plan = HomeInbox.plan(try index.files(), inbox: inbox, macName: "MacBook", sent: try HomeInbox.sent(index: index))
        XCTAssertEqual(plan.count, 2)
        XCTAssertTrue(plan.allSatisfy { $0.to.hasPrefix(inbox + "/MacBook/") })
        let rep = try HomeInbox.send(plan, index: index, label: "Sent 2 files home")
        XCTAssertEqual(rep.copied, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pics + "/a.jpg"))  // copies, not moves
        plan = HomeInbox.plan(try index.files(), inbox: inbox, macName: "MacBook", sent: try HomeInbox.sent(index: index))
        XCTAssertTrue(plan.isEmpty)
        try Data("three".utf8).write(to: URL(fileURLWithPath: pics + "/c.jpg"))
        _ = try scanFully(Scanner(index: index), URL(fileURLWithPath: pics))
        plan = HomeInbox.plan(try index.files(), inbox: inbox, macName: "MacBook", sent: try HomeInbox.sent(index: index))
        XCTAssertEqual(plan.map { ($0.from as NSString).lastPathComponent }, ["c.jpg"])
    }

    func testHeartbeatOfAnotherMacIsFreshForTenMinutes() {
        let t = TempDir()
        let now = Date()
        Heartbeat.write(to: [t.path], mac: "mini", name: "Mac mini", now: now)
        Heartbeat.write(to: [t.path], mac: "book", name: "MacBook", now: now)
        XCTAssertEqual(Heartbeat.others(in: [t.path], me: "book", now: now.addingTimeInterval(60)).map(\.name), ["Mac mini"])
        XCTAssertTrue(Heartbeat.others(in: [t.path], me: "book", now: now.addingTimeInterval(601)).isEmpty)
        XCTAssertTrue(Heartbeat.others(in: [t.path + "/missing"], me: "book").isEmpty)
    }
}
