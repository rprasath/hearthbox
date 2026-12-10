import XCTest
@testable import OrganizerCore

final class PersonExportTests: XCTestCase {
    func testSelectsThePersonsDocumentsIntoTopicFolders() throws {
        let t = TempDir()
        let a = t.write("Docs/Tax/form16.pdf", "a").standardizedFileURL.path
        let b = t.write("Inbox/form16.pdf", "b").standardizedFileURL.path
        let c = t.write("Inbox/passport.pdf", "c").standardizedFileURL.path
        let photo = t.write("Inbox/me.jpg", "d").standardizedFileURL.path
        let parked = t.write("Lib/Hearthbox Review/old.pdf", "e").standardizedFileURL.path
        let gone = "\(t.path)/Inbox/deleted.pdf"
        let index = try FileIndex.inMemory()
        let entries: [(String, FileKind)] = [(a, .document), (b, .document), (c, .document), (photo, .photo),
                                             (parked, .document), (gone, .document)]
        for (p, kind) in entries {
            try index.upsert(IndexedFile(path: p, root: t.path, size: 100, modified: Date(), sha256: p, kind: kind))
        }
        let topics = [a: "Tax", b: "Tax", c: DocumentTopics.notReadYet]
        let items = try PersonExport.plan(paths: [a, b, c, photo, parked, gone], index: index,
                                          topic: { topics[$0.path] ?? "Tax" },
                                          excludedPrefixes: ["\(t.path)/Lib/Hearthbox Review/"])
        let expected: [String] = ["Other/passport.pdf", "Tax/form16 (2).pdf", "Tax/form16.pdf"]
        XCTAssertEqual(Set(items.map(\.relativePath)), Set(expected))
        XCTAssertEqual(Set(items.map(\.source)), [a, b, c], "no photos, nothing in Review, nothing missing")

        let html = PersonExport.indexHTML(person: "Arjun <Kumar>", items: items)
        XCTAssertTrue(html.contains("Arjun &lt;Kumar&gt;'s documents"))
        XCTAssertTrue(html.contains("href=\"Tax/form16%20(2).pdf\""))
        XCTAssertTrue(html.contains("3 documents"))
        XCTAssertGreaterThan(PersonExport.imageSizeMB(for: items), 30)
        XCTAssertTrue(PersonExport.fileName(person: "Arjun/K").hasSuffix(".dmg"))
        XCTAssertFalse(PersonExport.fileName(person: "Arjun/K").contains("/"))
    }
}

final class ScanImportTests: XCTestCase {
    func testScansGoToTheInboxNeverOverAFile() {
        let t = TempDir()
        let date = Date(timeIntervalSince1970: 1_765_000_000)
        let first = ScanImport.destination(inbox: t.path, date: date)
        XCTAssertTrue(first.hasPrefix(t.path + "/Scan "))
        XCTAssertTrue(first.hasSuffix(".pdf"))
        FileManager.default.createFile(atPath: first, contents: Data("x".utf8))
        let second = ScanImport.destination(inbox: t.path, date: date)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(second.hasSuffix(" (2).pdf"))
        XCTAssertTrue(ScanImport.fileName(photo: true, date: date).hasPrefix("Photo "))
    }

    func testInboxIsAddedOnlyWhenNoChosenFolderHoldsIt() {
        XCTAssertTrue(ScanImport.inboxNeedsAdding("/Users/a/Hearthbox Inbox", roots: ["/Users/a/Documents"]))
        XCTAssertFalse(ScanImport.inboxNeedsAdding("/Users/a/Hearthbox Inbox", roots: ["/Users/a"]))
        XCTAssertFalse(ScanImport.inboxNeedsAdding("/Users/a/Hearthbox Inbox", roots: ["/Users/a/Hearthbox Inbox"]))
        XCTAssertTrue(ScanImport.inboxNeedsAdding("/Users/a/Hearthbox Inbox", roots: ["/Users/a/Hearthbox"]))
    }
}
