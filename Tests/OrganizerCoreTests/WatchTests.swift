import XCTest
@testable import OrganizerCore

/// Phase 3: folder watching turns FSEvents paths into small index updates.
final class FolderWatchPlannerTests: XCTestCase {
    let home = "/Users/me"

    func planner(_ roots: [String] = ["/Users/me", "/Users/me/Pictures/Lib"], excluded: Set<String> = ["/Users/me/Pictures/Lib/Hearthbox Review", "/Volumes/Backup/Copy"]) -> FolderWatchPlanner {
        FolderWatchPlanner(roots: roots, excluded: excluded, homePath: home)
    }

    func testPathGoesToTheDeepestRoot() {
        let p = planner()
        XCTAssertEqual(p.root(of: "/Users/me/Documents/a.pdf"), "/Users/me")
        XCTAssertEqual(p.root(of: "/Users/me/Pictures/Lib/2024/a.jpg"), "/Users/me/Pictures/Lib")
        XCTAssertNil(p.root(of: "/Users/other/a.jpg"))
        XCTAssertNil(p.root(of: "/Users/meme/a.jpg"))
    }

    func testIgnoredPaths() {
        let p = planner()
        let ignored = [
            "/Users/me/.ssh/config",                                   // hidden folder
            "/Users/me/Library/Mail/x.pdf",                            // the home's Library
            "/Users/me/Pictures/Photos Library.photoslibrary/resources/x.jpg", // package
            "/Users/me/Applications/Foo.app/Contents/Info.plist",
            "/Users/me/code/node_modules/a/readme.pdf",                // skipped folder name
            "/Users/me/Pictures/Lib/Hearthbox Review/Duplicates/a.jpg", // Review
            "/Users/me/Downloads/movie.mp4.crdownload",                // still downloading
            "/Users/me/Downloads/file.pdf.part",
        ]
        for path in ignored {
            XCTAssertTrue(p.actions(for: [WatchEvent(path: path)]).isEmpty, path)
        }
        // A file named like a skipped folder is still a file.
        XCTAssertEqual(p.actions(for: [WatchEvent(path: "/Users/me/Documents/Cache")]).count, 1)
        // "Library" deeper down is an ordinary folder.
        XCTAssertEqual(p.actions(for: [WatchEvent(path: "/Users/me/Documents/Library/a.pdf")]).count, 1)
    }

    func testCoalescesIntoOutermostFoldersAndDedupes() {
        let p = planner()
        let events = [
            WatchEvent(path: "/Users/me/Documents/a.pdf"),
            WatchEvent(path: "/Users/me/Documents/a.pdf"),
            WatchEvent(path: "/Users/me/Pictures/Trip", isDirectory: true),
            WatchEvent(path: "/Users/me/Pictures/Trip/Day 1", isDirectory: true),
            WatchEvent(path: "/Users/me/Pictures/Trip/Day 1/1.jpg"),
            WatchEvent(path: "/Users/me/Pictures/Lib/2024/b.jpg"),
        ]
        let a = p.actions(for: events)
        XCTAssertEqual(a, [
            WatchAction(root: "/Users/me", path: "/Users/me/Pictures/Trip", isFolder: true),
            WatchAction(root: "/Users/me", path: "/Users/me/Documents/a.pdf", isFolder: false),
            WatchAction(root: "/Users/me/Pictures/Lib", path: "/Users/me/Pictures/Lib/2024/b.jpg", isFolder: false),
        ])
    }

    func testMustRescanWalksTheFolderAndPackagesAreOneDocument() {
        let p = planner()
        XCTAssertEqual(p.actions(for: [WatchEvent(path: "/Users/me/Documents", mustRescan: true)]),
                       [WatchAction(root: "/Users/me", path: "/Users/me/Documents", isFolder: true)])
        XCTAssertEqual(p.actions(for: [WatchEvent(path: "/Users/me/Documents/Plan.pages/Data/preview.jpg")]),
                       [WatchAction(root: "/Users/me", path: "/Users/me/Documents/Plan.pages", isFolder: false)])
    }
}

final class ScannerUpdateTests: XCTestCase {
    func testUpdateAddsChangesAndRemovesWithoutAFullScan() throws {
        let t = TempDir()
        let index = try FileIndex.inMemory()
        let scanner = Scanner(index: index, homePath: "/nowhere")
        t.write("Docs/a.pdf", "aaa")
        t.write("Docs/b.pdf", "bbb")
        _ = try scanner.scan(root: t.url)
        XCTAssertEqual(try index.count(), 2)

        // A new file, reported on its own.
        let c = t.write("Docs/c.pdf", "ccc")
        var r = try scanner.update(paths: [c.path], root: t.url)
        XCTAssertEqual(r.added, 1)
        XCTAssertEqual(try index.count(), 3)

        // A deleted file is forgotten.
        try FileManager.default.removeItem(atPath: "\(t.path)/Docs/a.pdf")
        r = try scanner.update(paths: ["\(t.path)/Docs/a.pdf"], root: t.url)
        XCTAssertEqual(r.removed, 1)
        XCTAssertNil(try index.file(at: "\(t.path)/Docs/a.pdf"))

        // A folder: new files inside are added, files that left it are dropped.
        t.write("Trip/1.pdf", "1")
        t.write("Trip/2.pdf", "2")
        r = try scanner.update(paths: ["\(t.path)/Trip"], root: t.url)
        XCTAssertEqual(r.added, 2)
        try FileManager.default.removeItem(atPath: "\(t.path)/Trip/1.pdf")
        r = try scanner.update(paths: ["\(t.path)/Trip"], root: t.url)
        XCTAssertEqual(r.removed, 1)
        XCTAssertNotNil(try index.file(at: "\(t.path)/Docs/b.pdf"), "files outside the folder stay")

        // A whole folder deleted (moved away).
        try FileManager.default.removeItem(atPath: "\(t.path)/Trip")
        r = try scanner.update(paths: ["\(t.path)/Trip"], root: t.url)
        XCTAssertEqual(r.removed, 1)
        XCTAssertEqual(try index.count(), 2)
    }

    func testUpdateIgnoresSkippedFoldersAndOtherRoots() throws {
        let t = TempDir()
        let index = try FileIndex.inMemory()
        let review = "\(t.path)/\(ReviewFolder.name)"
        let scanner = Scanner(index: index, excludedPaths: [review], homePath: "/nowhere")
        let parked = t.write("\(ReviewFolder.name)/Duplicates/x.pdf", "x")
        let hidden = t.write(".secret/y.pdf", "y")
        let r = try scanner.update(paths: [parked.path, hidden.path, "/etc/hosts"], root: t.url)
        XCTAssertEqual(r.added, 0)
        XCTAssertEqual(try index.count(), 0)
    }
}

/// Phase 3: Automations rules and their safety guards.
final class InboxRuleTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let docs = "/Lib/Documents", review = "/Lib/Hearthbox Review"

    func item(_ name: String, ageDays: Double = 3, analysis: TopicSuggestion? = nil, text: String? = nil, folder: Bool = false) -> InboxItem {
        InboxItem(path: "/Users/me/Downloads/\(name)", size: 100, modified: now.addingTimeInterval(-ageDays * 86_400),
                  isFolder: folder, analysis: analysis, text: text)
    }

    func sure(_ topic: String, _ c: Double = 0.9, name: String? = nil) -> TopicSuggestion {
        TopicSuggestion(topic: topic, summary: "", confidence: c, engine: "Test", suggestedName: name)
    }

    func testSafetyGuards() {
        XCTAssertFalse(InboxRules.isSafeToTouch(item("a.pdf", ageDays: 30.0 / 86_400), now: now), "changed 30 s ago")
        XCTAssertTrue(InboxRules.isSafeToTouch(item("a.pdf", ageDays: 61.0 / 86_400), now: now))
        XCTAssertFalse(InboxRules.isSafeToTouch(item("a.pdf", ageDays: -1), now: now), "date in the future")
        for partial in ["film.mp4.crdownload", "x.part", "y.download", "z.opdownload"] {
            XCTAssertFalse(InboxRules.isSafeToTouch(item(partial), now: now), partial)
        }
        XCTAssertFalse(InboxRules.isSafeToTouch(item(".DS_Store"), now: now))
        XCTAssertFalse(InboxRules.isSafeToTouch(item("Some Folder", folder: true), now: now))
        XCTAssertTrue(InboxRules.isSafeToTouch(item("Plan.pages", folder: true), now: now))

        // Even an Automatic rule that matches never sees an unsettled file.
        var r = InboxRule(name: "PDFs", mode: .automatic, extensions: ["pdf"], topic: "Bills")
        r.mode = .automatic
        XCTAssertTrue(InboxRules.evaluate([item("new.pdf", ageDays: 10.0 / 86_400)], rules: [r], now: now,
                                          documentRoot: docs, reviewRoot: review).isEmpty)
    }

    func testDefaultRules() {
        let rules = InboxRule.defaults
        XCTAssertTrue(rules.allSatisfy { $0.mode == .suggest }, "nothing is automatic until the user says so")
        let items = [
            item("Scan0001.pdf", analysis: sure("Bills", name: "2024-03 Electricity Bill")),
            item("unsure.pdf", analysis: sure("Bills", 0.6)),
            item("Screenshot 2024-01-01 at 10.00.00.png", ageDays: 20),
            item("Screenshot 2024-02-01 at 10.00.00.png", ageDays: 3),
            item("Zoom.pkg", ageDays: 45),
            item("New.dmg", ageDays: 2),
        ]
        let m = InboxRules.evaluate(items, rules: rules, now: now, documentRoot: docs, reviewRoot: review)
        let byName = Dictionary(uniqueKeysWithValues: m.map { ($0.item.name, $0.move.to) })
        XCTAssertEqual(byName["Scan0001.pdf"], "/Lib/Documents/Bills/2024-03 Electricity Bill.pdf", "clear name for a meaningless one")
        XCTAssertNil(byName["unsure.pdf"])
        XCTAssertEqual(byName["Screenshot 2024-01-01 at 10.00.00.png"], "/Lib/Hearthbox Review/Cleanup/Screenshots/Screenshot 2024-01-01 at 10.00.00.png")
        XCTAssertNil(byName["Screenshot 2024-02-01 at 10.00.00.png"], "younger than 14 days")
        XCTAssertEqual(byName["Zoom.pkg"], "/Lib/Hearthbox Review/Cleanup/Old installers and archives/Zoom.pkg")
        XCTAssertNil(byName["New.dmg"])
        XCTAssertTrue(m.allSatisfy { !$0.automatic })
    }

    func testCustomRuleConditionsAllMatchAndFirstRuleWins() {
        let bank = InboxRule(name: "Bank", mode: .automatic, nameContains: "statement", extensions: [".PDF"], textContains: "hdfc", topic: "Bank")
        let anyPDF = InboxRule(name: "Old PDFs", extensions: ["pdf"], olderThanDays: 7, destination: .review)
        let items = [
            item("March Statement.pdf", text: "HDFC Bank account summary"),
            item("statement.pdf", text: "Other bank"),
            item("notes.pdf", ageDays: 10),
            item("notes2.pdf", ageDays: 1),
        ]
        let m = InboxRules.evaluate(items, rules: [bank, anyPDF], now: now, documentRoot: docs, reviewRoot: review)
        let byName = Dictionary(uniqueKeysWithValues: m.map { ($0.item.name, $0) })
        XCTAssertEqual(byName["March Statement.pdf"]?.move.to, "/Lib/Documents/Bank/March Statement.pdf")
        XCTAssertEqual(byName["March Statement.pdf"]?.automatic, true)
        XCTAssertNil(byName["statement.pdf"], "text does not match and it is too new for the second rule")
        XCTAssertEqual(byName["notes.pdf"]?.move.to, "/Lib/Hearthbox Review/Automations/Old PDFs/notes.pdf")
        XCTAssertNil(byName["notes2.pdf"])
        // An empty custom rule matches nothing; an Off rule is skipped.
        XCTAssertTrue(InboxRules.evaluate(items, rules: [InboxRule(name: "Empty")], now: now, documentRoot: docs, reviewRoot: review).isEmpty)
        var off = anyPDF; off.mode = .off
        XCTAssertTrue(InboxRules.evaluate(items, rules: [off], now: now, documentRoot: docs, reviewRoot: review).isEmpty)
    }

    func testNameClashesGetFreeNamesAndLabels() {
        let r = InboxRule(name: "PDFs", extensions: ["pdf"], topic: "Bills")
        let a = InboxItem(path: "/Users/me/Downloads/bill.pdf", modified: now.addingTimeInterval(-3600))
        let b = InboxItem(path: "/Users/me/Desktop/bill.pdf", modified: now.addingTimeInterval(-3600))
        let m = InboxRules.evaluate([a, b], rules: [r], now: now, documentRoot: docs, reviewRoot: review)
        XCTAssertEqual(Set(m.map(\.move.to)).count, 2)
        XCTAssertEqual(InboxRules.batchLabel(m, reviewRoot: review), "Automation: Filed 2 documents")
        let shot = InboxRules.evaluate([item("Screenshot 1.png", ageDays: 30)], rules: InboxRule.defaults, now: now, documentRoot: docs, reviewRoot: review)
        XCTAssertEqual(InboxRules.batchLabel(shot, reviewRoot: review), "Automation: Moved 1 file to Review")
    }

    func testRulesSurviveSavingAndOldSettingsGetDefaults() throws {
        let old = try JSONDecoder().decode(LibraryConfig.self, from: Data("{\"setupComplete\": true}".utf8))
        XCTAssertEqual(old.inboxRules, InboxRule.defaults)
        XCTAssertTrue(old.watchFolders)
        XCTAssertFalse(old.includeApplePhotos)
        var c = LibraryConfig()
        c.inboxRules.insert(InboxRule(name: "Mine", mode: .automatic, nameContains: "x"), at: 0)
        let back = try JSONDecoder().decode(LibraryConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.inboxRules, c.inboxRules)
    }

    func testListSeesTopLevelOnly() throws {
        let t = TempDir()
        t.write("a.pdf", "a")
        t.write("Sub/b.pdf", "b")
        let items = InboxRules.list(folders: [t.path])
        XCTAssertEqual(Set(items.map(\.name)), ["a.pdf", "Sub"])
        XCTAssertEqual(items.first { $0.name == "Sub" }?.isFolder, true)
    }
}

/// Phase 3: "Sort these" for dropped and opened files.
final class DropSortTests: XCTestCase {
    func testExpandWalksFoldersAndKeepsKnownKinds() {
        let t = TempDir()
        let a = t.write("Drop/a.jpg", "x")
        t.write("Drop/Sub/b.pdf", "x")
        t.write("Drop/.hidden.pdf", "x")
        t.write("Drop/notes.xyz", "x")
        t.write("Drop/node_modules/c.pdf", "x")
        t.write("Drop/Plan.pages/Index.zip", "x")
        let urls = DropSort.expand([t.url.appendingPathComponent("Drop"), a])
        XCTAssertEqual(Set(urls.map(\.lastPathComponent)), ["a.jpg", "b.pdf", "Plan.pages"], "each file once")
    }

    func testPlanSendsMediaByDateAndDocumentsByTopic() {
        let cal = Calendar(identifier: .gregorian)
        let date = cal.date(from: DateComponents(year: 2024, month: 3, day: 5))!
        var photo = IndexedFile(path: "/Users/me/Downloads/IMG_1.jpg", root: "/", size: 1, modified: date, sha256: "", kind: .photo)
        photo.captured = date
        let sure = IndexedFile(path: "/Users/me/Downloads/bill.pdf", root: "/", size: 1, modified: date, sha256: "", kind: .document)
        let unread = IndexedFile(path: "/Users/me/Downloads/x.pdf", root: "/", size: 1, modified: date, sha256: "", kind: .document)
        let inside = IndexedFile(path: "/Lib/Photos/2024/2024-03/IMG_2.jpg", root: "/Lib", size: 1, modified: date, sha256: "", kind: .photo)
        let analyses = ["/Users/me/Downloads/bill.pdf": DocumentAnalysis(path: sure.path, fileModified: date,
                                                                          suggestion: TopicSuggestion(topic: "Bills", summary: "", confidence: 0.9, engine: "T"))]
        let moves = DropSort.plan([photo, sure, unread, inside], analyses: analyses, photoRoot: "/Lib/Photos", documentRoot: "/Lib/Documents",
                                  layout: .byYear, calendar: cal)
        let byFrom = Dictionary(uniqueKeysWithValues: moves.map { ($0.from, $0.to) })
        XCTAssertEqual(byFrom[photo.path]?.hasPrefix("/Lib/Photos/2024/"), true)
        XCTAssertEqual(byFrom[sure.path], "/Lib/Documents/Bills/bill.pdf")
        XCTAssertEqual(byFrom[unread.path], "/Lib/Documents/\(Topics.needsYourCall)/x.pdf")
        XCTAssertNil(byFrom[inside.path], "already in the library")
    }
}

extension FolderWatchPlannerTests {
    func testRealPathsMapBackToTheRootAsIndexed() {
        let p = FolderWatchPlanner(roots: ["/tmp/lib"], excluded: [], homePath: home,
                                   resolve: { $0 == "/tmp/lib" ? "/private/tmp/lib" : $0 })
        XCTAssertEqual(p.actions(for: [WatchEvent(path: "/private/tmp/lib/a.pdf")]),
                       [WatchAction(root: "/tmp/lib", path: "/tmp/lib/a.pdf", isFolder: false)])
    }
}
