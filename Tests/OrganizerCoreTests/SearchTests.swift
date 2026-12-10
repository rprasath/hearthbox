import XCTest
@testable import OrganizerCore

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
}

private func file(_ name: String, kind: FileKind = .photo, date: Date) -> IndexedFile {
    IndexedFile(path: "/r/\(name)", root: "/r", size: 1000, modified: date, sha256: UUID().uuidString, kind: kind,
                captured: kind == .document ? nil : date, pixelWidth: 100, pixelHeight: 100)
}

// MARK: Query parsing

final class SearchQueryTests: XCTestCase {
    func testPlainWordsAndPhrases() {
        let f = SearchQuery.parse("blood test \"report card\"", calendar: utc)
        XCTAssertEqual(f.words, ["blood", "test", "\"report card\""], "phrases keep their quotes")
        XCTAssertEqual(SearchQuery.ftsExpression(f), "\"blood\"* AND \"test\"* AND \"report card\"")
    }

    func testFilterTokens() {
        let f = SearchQuery.parse("person:Arjun place:Goa kind:photos 2023 dog", calendar: utc)
        XCTAssertEqual(f.people, ["Arjun"])
        XCTAssertEqual(f.places, ["Goa"])
        XCTAssertEqual(f.kinds, [.photo])
        XCTAssertEqual(f.words, ["dog"])
        XCTAssertEqual(f.from, utc.date(from: DateComponents(year: 2023, month: 1, day: 1)))
        XCTAssertEqual(f.to, utc.date(from: DateComponents(year: 2023, month: 12, day: 31, hour: 23, minute: 59, second: 59)))
        let fts = SearchQuery.ftsExpression(f) ?? ""
        XCTAssertTrue(fts.contains("people : (\"arjun\"*)"), fts)
        XCTAssertTrue(fts.contains("places : (\"goa\"*)"), fts)
    }

    func testYearRangeAndDates() {
        let f = SearchQuery.parse("2020-2022", calendar: utc)
        XCTAssertEqual(f.from, utc.date(from: DateComponents(year: 2020, month: 1, day: 1)))
        XCTAssertEqual(f.to, utc.date(from: DateComponents(year: 2022, month: 12, day: 31, hour: 23, minute: 59, second: 59)))
        let g = SearchQuery.parse("after:2024-03 before:2024-05-10", calendar: utc)
        XCTAssertEqual(g.from, utc.date(from: DateComponents(year: 2024, month: 3, day: 1)))
        XCTAssertEqual(g.to, utc.date(from: DateComponents(year: 2024, month: 5, day: 10, hour: 23, minute: 59, second: 59)))
    }

    func testQuotesAndOperatorsCannotBreakTheQuery() {
        let f = SearchQuery.parse("AND OR \"x* NEAR", calendar: utc)
        let fts = SearchQuery.ftsExpression(f) ?? ""
        // Every term is quoted, so FTS operators in the input are plain words.
        XCTAssertFalse(fts.contains("\"\"\""), fts)
        XCTAssertNil(SearchQuery.ftsExpression(SearchFilters()))
    }

    func testTextRoundTrips() {
        let f = SearchQuery.parse("person:Amma Goa", calendar: utc)
        XCTAssertEqual(SearchQuery.parse(f.text, calendar: utc).people, ["Amma"])
    }
}

// MARK: Labels and entities

final class SearchContentTests: XCTestCase {
    func testLabelSynonyms() {
        let words = LabelSynonyms.expand(["golden_retriever", "beach"])
        XCTAssertTrue(words.contains("golden retriever"))
        for w in ["dog", "puppy", "beach", "sea"] { XCTAssertTrue(words.contains(w), w) }
        XCTAssertEqual(Set(words).count, words.count, "no repeats")
        XCTAssertTrue(LabelSynonyms.expand(["puppy"]).contains("dog"))
    }

    func testEntityExtraction() {
        let text = """
            HDFC Bank statement for Arjun Kumar, Bengaluru. Dated 12/03/2024.
            Amount due: ₹12,500.00. Contact support@hdfcbank.com or +91 98450 12345.
            PAN: ABCDE1234F. Aadhaar 1234 5678 9012.
            """
        let e = EntityExtractor.extract(text)
        func has(_ k: DocumentEntity.Kind, _ v: String) -> Bool { e.contains { $0.kind == k && $0.value.contains(v) } }
        XCTAssertTrue(has(.email, "support@hdfcbank.com"))
        XCTAssertTrue(has(.amount, "12,500"))
        XCTAssertTrue(has(.date, "12/03/2024"))
        XCTAssertTrue(has(.id, "234F"), "PAN is kept masked: \(e)")
        XCTAssertFalse(e.contains { $0.value.contains("ABCDE1234F") }, "full IDs are never stored")
        XCTAssertTrue(has(.id, "9012"))
        XCTAssertTrue(e.contains { $0.kind == .phone })
    }

    func testFamilyLinking() {
        let arjun = FamilyProfile(id: 1, name: "Arjun Kumar", aliases: ["Ajju"])
        let amma = FamilyProfile(id: 2, name: "Lakshmi", aliases: ["Amma"])
        let linked = EntityExtractor.linkedPeople(fileName: "report.pdf", text: "Student: Arjun Kumar, class 4",
                                                  entities: [DocumentEntity(.person, "Arjun Kumar")], people: [arjun, amma])
        XCTAssertEqual(linked.map(\.id), [1])
        let byAlias = EntityExtractor.linkedPeople(fileName: "x.pdf", text: "", entities: [DocumentEntity(.person, "Ajju")],
                                                   people: [arjun, amma])
        XCTAssertEqual(byAlias.map(\.id), [1])
        XCTAssertTrue(EntityExtractor.linkedPeople(fileName: "x.pdf", text: "nothing here", entities: [], people: [arjun, amma]).isEmpty)
    }
}

// MARK: Index

final class SearchIndexTests: XCTestCase {
    private func setUp(_ index: FileIndex) throws -> (beach: IndexedFile, dog: IndexedFile, bank: IndexedFile, school: IndexedFile) {
        let beach = file("IMG_1.jpg", date: day(2023, 5, 1))
        let dog = file("IMG_2.jpg", date: day(2021, 5, 1))
        let bank = file("statement.pdf", kind: .document, date: day(2024, 1, 1))
        let school = file("report-card.pdf", kind: .document, date: day(2022, 6, 1))
        for f in [beach, dog, bank, school] { try index.upsert(f) }
        let photos = PhotoContentStore(index: index)
        try photos.save(beach, PhotoContent(labels: [("beach", 0.9), ("sky", 0.8)], text: ""))
        try photos.save(dog, PhotoContent(labels: [("golden_retriever", 0.9)], text: "MILO"))
        let docs = DocumentTextScanner(store: DocumentTextStore(index: index)) { url in
            url.lastPathComponent == "statement.pdf"
                ? DocumentFullText(text: "HDFC Bank account statement. Balance ₹42,000.")
                : DocumentFullText(text: "Greenwood School progress report. Student: Arjun Kumar. Blood test normal.")
        }
        try docs.step(limit: 10)
        _ = try index.saveProfile(FamilyProfile(name: "Arjun Kumar"))
        return (beach, dog, bank, school)
    }

    func testSearchesPhotosAndDocumentsByContent() throws {
        let index = try FileIndex.inMemory()
        let f = try setUp(index)
        let store = SearchStore(index: index)
        XCTAssertEqual(try store.pendingCount(), 4)
        try SearchIndexer(store: store).step(limit: 100)
        XCTAssertEqual(try store.pendingCount(), 0)
        XCTAssertEqual(try store.count(), 4)

        func paths(_ q: String) throws -> [String] { try store.search(SearchQuery.parse(q, calendar: utc)).map(\.path) }
        XCTAssertEqual(try paths("beach"), [f.beach.path])
        XCTAssertEqual(try paths("puppy"), [f.dog.path])
        XCTAssertEqual(try paths("milo"), [f.dog.path], "text read from the photo")
        XCTAssertEqual(try paths("hdfc"), [f.bank.path])
        XCTAssertEqual(try paths("blood test"), [f.school.path])
        XCTAssertEqual(try paths("arjun school"), [f.school.path], "linked family name plus text")
        XCTAssertEqual(try paths("person:arjun"), [f.school.path])
        XCTAssertEqual(try paths("2023"), [f.beach.path], "a year alone lists that year")
        XCTAssertEqual(try paths("kind:documents"), [f.bank.path, f.school.path], "newest first")
        XCTAssertEqual(try paths("may 2021"), [f.dog.path], "date words")
        XCTAssertEqual(try paths("beach 2021"), [])

        let hit = try store.search(SearchQuery.parse("hdfc", calendar: utc)).first
        XCTAssertTrue(hit?.snippet.contains(SearchStore.markOpen + "HDFC" + SearchStore.markClose) ?? false, hit?.snippet ?? "")
    }

    func testRecencyBreaksTies() {
        let now = day(2025, 1, 1)
        XCTAssertGreaterThan(SearchStore.score(rank: -5, date: day(2024, 6, 1), now: now),
                             SearchStore.score(rank: -5, date: day(2015, 6, 1), now: now))
        XCTAssertGreaterThan(SearchStore.score(rank: -9, date: day(2015, 6, 1), now: now),
                             SearchStore.score(rank: -5, date: day(2024, 6, 1), now: now), "relevance wins")
    }

    func testIncrementalUpdatesMovesAndRemovals() throws {
        let index = try FileIndex.inMemory()
        let f = try setUp(index)
        let store = SearchStore(index: index)
        let indexer = SearchIndexer(store: store)
        try indexer.step(limit: 100)

        // New content read again: only that row is pending.
        try PhotoContentStore(index: index).save(f.beach, PhotoContent(labels: [("birthday_cake", 0.9)], text: ""),
                                                 at: Date().addingTimeInterval(5))
        XCTAssertEqual(try store.pendingCount(), 1)
        try indexer.step(limit: 100)
        XCTAssertEqual(try store.search(SearchQuery.parse("cake")).map(\.path), [f.beach.path])
        XCTAssertEqual(try store.search(SearchQuery.parse("beach")).map(\.path), [])

        // Moved: found under its new name, the old row is gone.
        try index.move(from: f.bank.path, to: "/r/Finance/HDFC 2024.pdf")
        XCTAssertEqual(try store.pendingCount(), 1)
        try indexer.step(limit: 100)
        XCTAssertEqual(try store.search(SearchQuery.parse("hdfc")).map(\.path), ["/r/Finance/HDFC 2024.pdf"])
        XCTAssertEqual(try store.count(), 4)

        // Removed: gone from the index and the full-text table.
        try index.remove(path: f.dog.path)
        XCTAssertEqual(try store.search(SearchQuery.parse("puppy")).count, 0)
        try indexer.step(limit: 100)
        XCTAssertEqual(try store.count(), 3)
        XCTAssertEqual(Int(try index.db.query("SELECT COUNT(*) AS n FROM search_fts").first?.int("n") ?? 0), 3)
    }

    func testRenamingFamilyAndNamingPlacesRebuildRows() throws {
        let index = try FileIndex.inMemory()
        _ = try setUp(index)
        let store = SearchStore(index: index)
        let indexer = SearchIndexer(store: store)
        try indexer.step(limit: 100)
        XCTAssertEqual(try store.pendingCount(), 0)

        var arjun = try index.profiles()[0]
        arjun.aliases = ["Ajju"]
        _ = try index.saveProfile(arjun)
        XCTAssertEqual(try store.pendingCount(), 0)
        try indexer.step(limit: 100)  // notices the change and marks rows
        try indexer.step(limit: 100)
        XCTAssertEqual(try store.search(SearchQuery.parse("ajju")).count, 1)

        try PlaceStore(index: index).save(key: "1,1", name: "Goa", country: "India")
        try indexer.step(limit: 1)  // notices the change, marks both photos and rebuilds one
        XCTAssertEqual(try store.pendingCount(), 1, "the other photo row is waiting to be rebuilt")
    }

    func testExcludedFoldersKeepNamesButNotContent() throws {
        let index = try FileIndex.inMemory()
        let f = try setUp(index)
        let store = SearchStore(index: index)
        try SearchIndexer(store: store, excludedFolders: ["/r"]).step(limit: 100)
        XCTAssertEqual(try store.search(SearchQuery.parse("hdfc")).count, 0)
        XCTAssertEqual(try store.search(SearchQuery.parse("statement")).map(\.path), [f.bank.path])
        try store.forgetContent(under: ["/r"])
        XCTAssertEqual(try PhotoContentStore(index: index).pendingCount(), 2)
    }

    func testUpgradesVersion4Index() throws {
        let data = TempDir()
        let path = data.url.appendingPathComponent("index.sqlite").path
        do {
            let v4 = try FileIndex(path: path)
            try v4.upsert(file("a.jpg", date: day(2024, 1, 1)))
            try v4.setFavourite(true, paths: ["/r/a.jpg"])
            for t in ["photo_content", "doc_text", "search_items", "search_fts"] { try v4.db.execute("DROP TABLE \(t)") }
            try v4.db.execute("PRAGMA user_version=4")
        }
        let index = try FileIndex(path: path)
        XCTAssertEqual(index.schemaVersion, FileIndex.currentSchemaVersion)
        XCTAssertEqual(try index.count(), 1)
        XCTAssertEqual(try index.favourites(), ["/r/a.jpg"])
        XCTAssertEqual(try SearchStore(index: index).pendingCount(), 1)
        XCTAssertEqual(try PhotoContentStore(index: index).pendingCount(), 1)
    }
}
