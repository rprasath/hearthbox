import XCTest
@testable import OrganizerCore

private func when(_ y: Int) -> Date { DateComponents(calendar: .init(identifier: .gregorian), year: y, month: 5, day: 1, hour: 12).date! }

private func file(_ path: String, _ kind: FileKind, _ y: Int = 2024) -> IndexedFile {
    IndexedFile(path: path, root: "/r", size: 10, modified: when(y), sha256: UUID().uuidString, kind: kind,
                captured: kind == .document ? nil : when(y))
}

final class SidebarTests: XCTestCase {
    func testOldSelectionsMoveToTheNearestNewItem() {
        XCTAssertEqual(SidebarItem.restore("photos"), .library)
        XCTAssertEqual(SidebarItem.restore("documents"), .allDocuments)
        XCTAssertEqual(SidebarItem.restore("sortDocuments"), .toSort)
        XCTAssertEqual(SidebarItem.restore("duplicates"), .photoDuplicates)
        XCTAssertEqual(SidebarItem.restore("family"), .byPerson)
        for kept in ["people", "memories", "places", "similar", "freeUp", "cleanup", "space", "backup", "search"] {
            XCTAssertEqual(SidebarItem.restore(kept).rawValue, kept)
        }
        XCTAssertEqual(SidebarItem.restore(nil), .today, "a first launch opens Today")
        XCTAssertEqual(SidebarItem.restore("somethingRemoved"), .library)
        for item in SidebarItem.allCases { XCTAssertEqual(SidebarItem.restore(item.rawValue), item, "new values round-trip") }
    }

    func testCollapsedSectionsRoundTrip() {
        let s: Set<SidebarSection> = [.photos, .safety]
        XCTAssertEqual(SidebarSection.decode(SidebarSection.encode(s)), s)
        XCTAssertEqual(SidebarSection.decode(""), [])
        XCTAssertEqual(SidebarSection.decode("photos,bogus"), [.photos])
    }

    func testDuplicatesAreScopedByKind() {
        let photo = DuplicateGroup(kind: .exact, keep: file("/r/a.jpg", .photo), extras: [file("/r/b.jpg", .photo)])
        let video = DuplicateGroup(kind: .exact, keep: file("/r/a.mov", .video), extras: [file("/r/b.mov", .video)])
        let doc = DuplicateGroup(kind: .exact, keep: file("/r/a.pdf", .document), extras: [file("/r/b.pdf", .document)])
        let other = DuplicateGroup(kind: .exact, keep: file("/r/a.zip", .other), extras: [file("/r/b.zip", .other)])
        let all = [photo, video, doc, other]
        XCTAssertEqual(DuplicateScope.media.filter(all), [photo, video])
        XCTAssertEqual(DuplicateScope.documents.filter(all), [doc, other])
        XCTAssertEqual(DuplicateScope.media.filter(all).count + DuplicateScope.documents.filter(all).count, all.count,
                       "every group has exactly one screen")
    }

    func testDocumentTopics() {
        let sorted = file("/lib/Documents/Finance/2024 HDFC.pdf", .document)
        let pending = file("/r/scan.pdf", .document)
        let changed = file("/r/bill.pdf", .document)
        let unread = file("/r/new.pdf", .document, 2025)
        let a = DocumentAnalysis(path: pending.path, fileModified: pending.modified,
                                 suggestion: TopicSuggestion(topic: "Medical", summary: "", confidence: 0.9, engine: "t"))
        func topic(_ f: IndexedFile) -> String {
            DocumentTopics.topic(of: f, libraryRoot: "/lib/Documents", chosen: f == changed ? "Bills" : nil,
                                 analysis: f == pending ? a : nil)
        }
        XCTAssertEqual(topic(sorted), "Finance")
        XCTAssertEqual(topic(pending), "Medical")
        XCTAssertEqual(topic(changed), "Bills")
        XCTAssertEqual(topic(unread), DocumentTopics.notReadYet)
        let groups = DocumentTopics.group([unread, sorted, pending, changed], topic: topic)
        XCTAssertEqual(groups.map(\.topic), ["Bills", "Finance", "Medical", DocumentTopics.notReadYet])
    }

    func testPersonDocuments() throws {
        let index = try FileIndex.inMemory()
        let arjun = try index.saveProfile(FamilyProfile(name: "Arjun Kumar", aliases: ["Ajju"]))
        let amma = try index.saveProfile(FamilyProfile(name: "Lakshmi"))
        let assigned = file("/r/report.pdf", .document, 2022)
        let mentioned = file("/r/letter.pdf", .document, 2024)
        let other = file("/r/amma.pdf", .document, 2023)
        let photo = file("/r/IMG_1.jpg", .photo)
        for f in [assigned, mentioned, other, photo] { try index.upsert(f) }
        var a = DocumentAnalysis(path: assigned.path, fileModified: assigned.modified,
                                 suggestion: TopicSuggestion(topic: "School", summary: "", confidence: 0.9, engine: "t"))
        a.personID = arjun.id
        try index.saveAnalysis(a)
        var b = DocumentAnalysis(path: other.path, fileModified: other.modified,
                                 suggestion: TopicSuggestion(topic: "Medical", summary: "", confidence: 0.9, engine: "t"))
        b.personID = amma.id
        try index.saveAnalysis(b)
        try DocumentTextScanner(store: DocumentTextStore(index: index)) { url in
            DocumentFullText(text: url.lastPathComponent == "letter.pdf" ? "Dear Ajju, your exam results" : "Nothing here")
        }.step(limit: 10)
        try SearchIndexer(store: SearchStore(index: index)).step(limit: 100)

        XCTAssertEqual(try PersonDocuments.paths(for: arjun, index: index), [assigned.path, mentioned.path],
                       "assigned first, then mentioned by nickname; photos and other people's documents left out")
        XCTAssertEqual(try PersonDocuments.paths(for: amma, index: index), [other.path])
    }
}
