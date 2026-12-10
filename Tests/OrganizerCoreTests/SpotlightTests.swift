import CoreSpotlight
import XCTest
@testable import OrganizerCore

private final class FakeSpotlight: SpotlightIndexing, @unchecked Sendable {
    var items: [String: SpotlightItem] = [:]
    var removedAll = 0
    func index(_ items: [SpotlightItem]) throws { for i in items { self.items[i.id] = i } }
    func remove(ids: [String]) throws { for id in ids { items[id] = nil } }
    func removeAll() throws { items = [:]; removedAll += 1 }
}

final class SpotlightTests: XCTestCase {
    private func date(_ y: Int) -> Date { DateComponents(calendar: .init(identifier: .gregorian), year: y, month: 5, day: 1, hour: 12).date! }

    func testItemBuilding() {
        let photo = IndexedFile(path: "/r/IMG_1.jpg", root: "/r", size: 1, modified: date(2023), sha256: "a", kind: .photo,
                                captured: date(2023))
        let doc = SearchDocuments.photo(photo, labels: ["beach", "golden_retriever"], text: "MILO", people: ["Arjun"], place: "Goa")
        let item = SpotlightItem.make(doc, file: photo, thumbnail: URL(fileURLWithPath: "/t/a.jpg"))
        XCTAssertEqual(item.id, "/r/IMG_1.jpg")
        XCTAssertEqual(item.domain, SpotlightItem.photosDomain)
        XCTAssertEqual(item.title, "IMG_1.jpg")
        XCTAssertEqual(item.people, ["Arjun"])
        XCTAssertEqual(item.place, "Goa")
        XCTAssertTrue(item.keywords.contains("beach") && item.keywords.contains("dog") && item.keywords.contains("Goa"), "\(item.keywords)")
        XCTAssertTrue(item.snippet.contains("Arjun") && item.snippet.contains("Goa"))
        XCTAssertEqual(item.contentType, "public.jpeg")
        let cs = item.searchableItem()
        XCTAssertEqual(cs.uniqueIdentifier, "/r/IMG_1.jpg")
        XCTAssertEqual(cs.attributeSet.title, "IMG_1.jpg")
        XCTAssertEqual(cs.attributeSet.thumbnailURL?.path, "/t/a.jpg")
        XCTAssertEqual(cs.attributeSet.contentCreationDate, date(2023))

        let pdf = IndexedFile(path: "/r/statement.pdf", root: "/r", size: 1, modified: date(2024), sha256: "b", kind: .document)
        let d = SearchDocuments.document(pdf, text: "HDFC Bank statement\nBalance", entities: [], linked: [], analysis: nil)
        let di = SpotlightItem.make(d, file: pdf, thumbnail: nil)
        XCTAssertEqual(di.domain, SpotlightItem.documentsDomain)
        XCTAssertEqual(di.snippet, "HDFC Bank statement Balance")
        XCTAssertEqual(di.contentType, "com.adobe.pdf")
    }

    func testIndexerAddsAndRemovesSpotlightItems() throws {
        let index = try FileIndex.inMemory()
        let a = IndexedFile(path: "/r/a.jpg", root: "/r", size: 1, modified: date(2023), sha256: "a", kind: .photo, captured: date(2023))
        let b = IndexedFile(path: "/r/b.pdf", root: "/r", size: 1, modified: date(2024), sha256: "b", kind: .document)
        try index.upsert(a); try index.upsert(b)
        let fake = FakeSpotlight()
        let store = SearchStore(index: index)
        let indexer = SearchIndexer(store: store, spotlight: fake)
        try indexer.step(limit: 100)
        XCTAssertEqual(Set(fake.items.keys), [a.path, b.path])

        try index.move(from: b.path, to: "/r/Finance/b.pdf")
        try indexer.step(limit: 100)  // re-adds under the new path
        try indexer.step(limit: 100)  // idle: removes the old path
        XCTAssertEqual(Set(fake.items.keys), [a.path, "/r/Finance/b.pdf"])

        try index.remove(path: a.path)
        try indexer.step(limit: 100)
        XCTAssertEqual(Set(fake.items.keys), ["/r/Finance/b.pdf"])

        // Turned off: everything comes out, once.
        let off = SearchIndexer(store: store, spotlight: fake, spotlightEnabled: false)
        try off.step(limit: 100)
        try off.step(limit: 100)
        XCTAssertTrue(fake.items.isEmpty)
        XCTAssertEqual(fake.removedAll, 1)
        // Back on: every row is built again and added.
        try SpotlightSync.addEverything(store: store)
        try indexer.step(limit: 100)
        XCTAssertEqual(Set(fake.items.keys), ["/r/Finance/b.pdf"])
    }

    func testSensitivityRule() {
        for t in ["Tax", "Medical", "ID & Certificates", "Health records", "Passports", "Income Tax 2024"] {
            XCTAssertTrue(SpotlightPrivacy.isSensitiveTopic(t), t)
        }
        for t in ["Travel", "Work", "Receipts & Purchases", "Taxis", "Ideas", "Home & Utilities", "Not read yet", ""] {
            XCTAssertFalse(SpotlightPrivacy.isSensitiveTopic(t), t)
        }
        XCTAssertTrue(SpotlightPrivacy.isSensitive(topic: "Travel", entities: [DocumentEntity(.id, "ABCDE1234F")]))
        XCTAssertFalse(SpotlightPrivacy.isSensitive(topic: "Travel", entities: [DocumentEntity(.amount, "₹500")]))
    }

    func testSensitiveDocumentsStayOutOfSpotlightUnlessIncluded() throws {
        let index = try FileIndex.inMemory()
        let tax = IndexedFile(path: "/r/form16.pdf", root: "/r", size: 1, modified: date(2024), sha256: "t", kind: .document)
        let pan = IndexedFile(path: "/r/letter.pdf", root: "/r", size: 1, modified: date(2024), sha256: "p", kind: .document)
        let trip = IndexedFile(path: "/r/itinerary.pdf", root: "/r", size: 1, modified: date(2024), sha256: "i", kind: .document)
        for f in [tax, pan, trip] { try index.upsert(f) }
        try index.saveAnalysis(DocumentAnalysis(path: tax.path, fileModified: tax.modified,
                                                suggestion: TopicSuggestion(topic: "Tax", summary: "", confidence: 1, engine: "k")))
        try DocumentTextStore(index: index).save(pan, text: DocumentFullText(text: "PAN ABCDE1234F", ocrPages: 0),
                                                 entities: [DocumentEntity(.id, "ABCDE1234F")])
        let fake = FakeSpotlight()
        let store = SearchStore(index: index)
        var indexer = SearchIndexer(store: store, spotlight: fake)
        try indexer.step(limit: 100)
        XCTAssertEqual(Set(fake.items.keys), [trip.path])
        XCTAssertEqual(try store.count(), 3, "still searchable inside Hearthbox")

        indexer.spotlightIncludesSensitive = true
        try store.markAllDirty()
        try indexer.step(limit: 100)
        XCTAssertEqual(Set(fake.items.keys), [tax.path, pan.path, trip.path])

        indexer.spotlightIncludesSensitive = false
        try store.markAllDirty()
        try indexer.step(limit: 100)
        XCTAssertEqual(Set(fake.items.keys), [trip.path], "turning it off takes them out again")
    }
}
