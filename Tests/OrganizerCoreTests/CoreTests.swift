import XCTest
@testable import OrganizerCore

final class TempDir {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("organizer-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ rel: String, _ text: String) -> URL {
        let u = url.appendingPathComponent(rel)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.data(using: .utf8)!.write(to: u)
        return u
    }
    var path: String { url.standardizedFileURL.path }
}

/// Phase 1 scan plus the background fingerprint queue run to the end, as the app does over time.
@discardableResult
func scanFully(_ scanner: OrganizerCore.Scanner, _ root: URL) throws -> ScanResult {
    let r = try scanner.scan(root: root)
    try Fingerprinter(index: scanner.index).fingerprintAll()
    return r
}

func photo(_ name: String, sha: String = UUID().uuidString, w: Int = 100, h: Int = 100, size: Int64 = 1000,
           date: Date? = nil, phash: UInt64? = nil, root: String = "/r") -> IndexedFile {
    IndexedFile(path: "\(root)/\(name)", root: root, size: size, modified: date ?? Date(timeIntervalSince1970: 0),
                sha256: sha, kind: .photo, captured: date, pixelWidth: w, pixelHeight: h, perceptualHash: phash)
}

final class FileKindTests: XCTestCase {
    func testExtensions() {
        XCTAssertEqual(FileKind(fileExtension: "HEIC"), .photo)
        XCTAssertEqual(FileKind(fileExtension: "nef"), .photo)
        XCTAssertEqual(FileKind(fileExtension: "mov"), .video)
        XCTAssertEqual(FileKind(fileExtension: "docx"), .document)
        XCTAssertEqual(FileKind(fileExtension: "zip"), .other)
    }
}

final class FingerprintTests: XCTestCase {
    func testKnownHash() throws {
        let t = TempDir()
        let u = t.write("a.txt", "abc")
        XCTAssertEqual(try Fingerprint.sha256(of: u),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}

final class ScannerTests: XCTestCase {
    func testIncrementalScan() throws {
        let t = TempDir()
        t.write("Docs/tax.pdf", "form 16")
        t.write("Docs/notes.txt", "hello")
        t.write("ignore.zip", "zip")
        t.write("\(ReviewFolder.name)/old.txt", "skip me")
        let index = try FileIndex.inMemory()
        let scanner = Scanner(index: index)

        var r = try scanner.scan(root: t.url)
        XCTAssertEqual(r.added, 2)
        XCTAssertEqual(try index.count(), 2)

        r = try scanner.scan(root: t.url)
        XCTAssertEqual(r.unchanged, 2)
        XCTAssertEqual(r.added, 0)

        // Change one file (different size), delete the other.
        t.write("Docs/notes.txt", "hello again")
        try FileManager.default.removeItem(at: t.url.appendingPathComponent("Docs/tax.pdf"))
        r = try scanner.scan(root: t.url)
        XCTAssertEqual(r.changed, 1)
        XCTAssertEqual(r.removed, 1)
        XCTAssertEqual(try index.count(), 1)
    }
}

final class DuplicateTests: XCTestCase {
    func testExactCopiesKeepBest() {
        let a = photo("IMG_1.HEIC", sha: "x", w: 4032, h: 3024, size: 3_000_000)
        let b = photo("copy/IMG_1.HEIC", sha: "x", w: 4032, h: 3024, size: 3_000_000)
        let groups = DuplicateFinder().findGroups(in: [b, a])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].kind, .exact)
        XCTAssertEqual(groups[0].keep.path, a.path) // shorter path wins the tie
    }

    func testSameImageDifferentQuality() {
        let base: UInt64 = 0xF0F0_1234_ABCD_5678
        let original = photo("IMG_4821.HEIC", w: 4032, h: 3024, size: 3_100_000, date: Date(), phash: base)
        let whatsapp = photo("IMG-20241222-WA0011.jpg", w: 1600, h: 1200, size: 412_000, phash: base ^ 0b101)
        let other = photo("beach.jpg", w: 4000, h: 3000, phash: ~base)
        let groups = DuplicateFinder().findGroups(in: [whatsapp, original, other])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].kind, .sameImage)
        XCTAssertEqual(groups[0].keep.name, "IMG_4821.HEIC")
        XCTAssertEqual(groups[0].extras.map(\.name), ["IMG-20241222-WA0011.jpg"])
    }

    func testBandClusteringFindsAllWithinDistance() {
        // Random hashes plus near-copies flipped in up to 6 bits must always be grouped.
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let h = UInt64.random(in: .min ... .max, using: &rng)
            var flipped = h
            for _ in 0..<6 { flipped ^= 1 << UInt64.random(in: 0..<64, using: &rng) }
            let clusters = DuplicateFinder.cluster([h, flipped], maxDistance: 6)
            XCTAssertEqual(clusters.count, 1)
        }
    }

    func testReviewMovesAvoidCollisions() {
        let g = DuplicateGroup(kind: .exact, keep: photo("a.jpg", root: "/r1"),
                               extras: [photo("x/a.jpg", root: "/r1"), photo("x/a.jpg", root: "/r2")])
        let moves = DuplicateFinder.reviewMoves(for: [g], reviewRoot: "/nonexistent/Review")
        XCTAssertEqual(Set(moves.map(\.to)).count, 2)
    }
}

final class EventTests: XCTestCase {
    func testEventsSplitOnGaps() {
        let d0 = Date(timeIntervalSince1970: 1_700_000_000)
        let photos = [0.0, 1, 2, 30, 31, 100].map { photo("p\($0).jpg", date: d0.addingTimeInterval($0 * 3600)) }
        let events = PhotoOrganizer.events(photos, gapHours: 8)
        XCTAssertEqual(events.map(\.photos.count), [3, 2, 1])
    }

    func testPlanByYear() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.date(from: DateComponents(year: 2019, month: 7, day: 4))!
        let moves = PhotoOrganizer.plan([photo("a.jpg", date: d)], layout: .byYear, libraryRoot: "/lib", calendar: cal)
        XCTAssertEqual(moves.first?.to, "/lib/2019/2019-07/a.jpg")
    }
}

final class MoverTests: XCTestCase {
    func testMoveAndUndo() throws {
        let t = TempDir()
        t.write("in/a.txt", "a")
        t.write("out/a.txt", "already here")
        let index = try FileIndex.inMemory()
        _ = try Scanner(index: index).scan(root: t.url)
        let mover = FileMover(index: index)
        let report = try mover.apply([PlannedMove(from: "\(t.path)/in/a.txt", to: "\(t.path)/out/a.txt")])
        XCTAssertEqual(report.moved, 1)
        // Never overwrites: lands as "a (2).txt".
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(t.path)/out/a (2).txt"))
        XCTAssertNotNil(try index.file(at: "\(t.path)/out/a (2).txt"))

        XCTAssertEqual(try mover.undo(batch: report.batch), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(t.path)/in/a.txt"))
    }
}

final class DocumentTests: XCTestCase {
    func testKeywordClassifier() async throws {
        let c = KeywordClassifier()
        let s = try await c.suggest(fileName: "Form16_FY2023-24.pdf", text: "TDS certificate assessment year 2024-25", topics: Topics.defaults)
        XCTAssertEqual(s.topic, "Tax")
        XCTAssertGreaterThanOrEqual(s.confidence, DocumentOrganizer.confidenceThreshold)

        let unknown = try await c.suggest(fileName: "notes.txt", text: "wifi codes", topics: Topics.defaults)
        XCTAssertEqual(unknown.topic, Topics.needsYourCall)
    }

    func testLearnedChoiceWins() async throws {
        let c = KeywordClassifier(learned: ["hdfc": "Finance"])
        let s = try await c.suggest(fileName: "hdfc_tax_doc.pdf", text: "", topics: Topics.defaults)
        XCTAssertEqual(s.topic, "Finance")
    }

    func testTopicMatching() {
        XCTAssertEqual(Topics.match("home and utilities", in: ["Home & Utilities"]), nil)
        XCTAssertEqual(Topics.match("Home & utilities", in: ["Home & Utilities"]), "Home & Utilities")
        XCTAssertEqual(Topics.match("tax", in: Topics.defaults), "Tax")
    }

    func testPlanSkipsNeedsYourCall() {
        let f = IndexedFile(path: "/d/a.pdf", root: "/d", size: 1, modified: Date(), sha256: "s", kind: .document)
        let ok = DocumentSuggestion(file: f, suggestion: TopicSuggestion(topic: "Tax", summary: "", confidence: 1, engine: "t"),
                                    chosenTopic: "Tax", approved: true)
        var unsure = ok; unsure.chosenTopic = Topics.needsYourCall
        XCTAssertEqual(DocumentOrganizer.plan([ok], libraryRoot: "/lib").first?.to, "/lib/Tax/a.pdf")
        XCTAssertTrue(DocumentOrganizer.plan([unsure], libraryRoot: "/lib").isEmpty)
    }

    func testLearnableKeywords() {
        XCTAssertEqual(DocumentOrganizer.learnableKeywords(fromFileName: "HDFC_statement_Mar_final.pdf"), ["hdfc", "statement"])
    }
}

final class BackupTests: XCTestCase {
    func testCopiesOnlyChangesAndVerifies() throws {
        let src = TempDir(), dst = TempDir()
        src.write("Pictures/a.jpg", "photo a")
        src.write("Pictures/b.pdf", "doc b")
        let index = try FileIndex.inMemory()
        let scanner = Scanner(index: index)
        try scanFully(scanner, src.url)
        let engine = BackupEngine(index: index)

        var r = try engine.run(roots: [src.path], destRoot: dst.path)
        XCTAssertEqual(r.copied, 2)
        var s = try engine.status(roots: [src.path], destRoot: dst.path)
        XCTAssertEqual(s.pendingFiles, 0)

        r = try engine.run(roots: [src.path], destRoot: dst.path)
        XCTAssertEqual(r.copied, 0)

        src.write("Pictures/c.jpg", "new photo")
        try scanFully(scanner, src.url)
        s = try engine.status(roots: [src.path], destRoot: dst.path)
        XCTAssertEqual(s.pendingFiles, 1)
        r = try engine.run(roots: [src.path], destRoot: dst.path)
        XCTAssertEqual(r.copied, 1)

        // Corrupt a backup copy: the rolling check notices and the next run repairs it.
        let name = BackupEngine.destinationNames(for: [src.path])[src.path]!
        try "garbage".data(using: .utf8)!.write(to: dst.url.appendingPathComponent("\(name)/Pictures/a.jpg"))
        r = try engine.run(roots: [src.path], destRoot: dst.path, verifyFraction: 1)
        XCTAssertEqual(r.mismatched.count, 1)
        r = try engine.run(roots: [src.path], destRoot: dst.path)
        XCTAssertEqual(r.copied, 1)
    }

    func testMovedFileIsRelocatedNotRecopied() throws {
        let src = TempDir(), dst = TempDir()
        src.write("a.jpg", "photo a")
        let index = try FileIndex.inMemory()
        let scanner = Scanner(index: index)
        try scanFully(scanner, src.url)
        let engine = BackupEngine(index: index)
        _ = try engine.run(roots: [src.path], destRoot: dst.path)

        try FileManager.default.createDirectory(at: src.url.appendingPathComponent("2024"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: src.url.appendingPathComponent("a.jpg"), to: src.url.appendingPathComponent("2024/a.jpg"))
        try scanFully(scanner, src.url)
        let r = try engine.run(roots: [src.path], destRoot: dst.path)
        XCTAssertEqual(r.relocated, 1)
        XCTAssertEqual(r.copied, 0)
    }
}
