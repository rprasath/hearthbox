import XCTest
@testable import OrganizerCore

/// Times content reading on real files. Skipped unless SEARCH_BENCH_DIR names a folder of photos
/// and documents (only read, never changed).
final class SearchBenchmark: XCTestCase {
    func testTimings() throws {
        guard let dir = ProcessInfo.processInfo.environment["SEARCH_BENCH_DIR"] else { throw XCTSkip("SEARCH_BENCH_DIR not set") }
        let urls = (FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []).filter { !$0.hasDirectoryPath }
        let photos = urls.filter { ["jpg", "jpeg", "heic", "png"].contains($0.pathExtension.lowercased()) }.prefix(40)
        let docs = urls.filter { ["pdf", "txt", "docx", "rtf", "md", "pages"].contains($0.pathExtension.lowercased()) }
        let analyzer = VisionPhotoContentAnalyzer()
        var t = Date()
        for u in photos {
            guard let img = PhotoMetadata.thumbnail(of: u, maxPixel: 2048) else { continue }
            let c = try analyzer.analyze(img)
            print("PHOTO \(u.lastPathComponent): \(c.labels.prefix(5).map(\.name)) text=\(c.text.prefix(40).debugDescription)")
        }
        let perPhoto = Date().timeIntervalSince(t) / Double(max(1, photos.count))
        t = Date()
        for u in docs {
            let t0 = Date()
            defer { print("  took \(String(format: "%.2f", Date().timeIntervalSince(t0))) s") }
            let d = DocumentTextExtractor.extract(u)
            let e = EntityExtractor.extract(d.text)
            print("DOC \(u.lastPathComponent): \(d.text.count) chars, ocr pages \(d.ocrPages), entities \(e.map { "\($0.kind.rawValue)=\($0.value)" })")
        }
        let perDoc = Date().timeIntervalSince(t) / Double(max(1, docs.count))
        print(String(format: "TIMING per photo %.3f s (%d), per document %.3f s (%d)", perPhoto, photos.count, perDoc, docs.count))
    }
}

final class SearchBackgroundOCRProbe: XCTestCase {
    func testAccurateOCRAtBackgroundPriority() throws {
        guard let file = ProcessInfo.processInfo.environment["SEARCH_BENCH_SCAN"] else { throw XCTSkip("SEARCH_BENCH_SCAN not set") }
        let done = expectation(description: "ocr")
        Task.detached(priority: .background) {
            let t = Date()
            let d = DocumentTextExtractor.extract(URL(fileURLWithPath: file))
            print("BG OCR \(d.text.count) chars in \(Date().timeIntervalSince(t)) s")
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
    }
}

/// Asks the real on-device model. Skipped unless SEARCH_ASK names a question.
final class AskProbe: XCTestCase {
    func testAsk() async throws {
        guard let q = ProcessInfo.processInfo.environment["SEARCH_ASK"] else { throw XCTSkip("SEARCH_ASK not set") }
        let ctx = QuestionContext(people: ["Arjun Kumar", "Amma"], places: ["Goa", "Bengaluru"], topics: ["Finance", "Medical", "School"])
        guard let engine = QuestionInterpreters.best() else { print("ASK no model on this Mac"); return }
        let t = Date()
        let r = try await engine.read(q, context: ctx)
        let f = await NaturalQuery.interpret(q, engine: engine, context: ctx)
        print("ASK model \(r) in \(Date().timeIntervalSince(t)) s -> \(f.text)")
    }
}
