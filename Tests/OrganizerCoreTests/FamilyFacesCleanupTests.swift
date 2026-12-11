import CoreGraphics
import XCTest
@testable import OrganizerCore

func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
    Calendar(identifier: .gregorian).date(from: DateComponents(year: y, month: m, day: d))!
}

let amma = FamilyProfile(id: 1, name: "Lakshmi Raman", aliases: ["Amma"], relationship: "Mother", dateOfBirth: date(1962, 3, 5),
                         ids: [PersonID(label: "PAN", number: "ABCDE1234F"), PersonID(label: "Bank account", number: "000123456789")], emails: ["lakshmi@example.com"],
                         phones: ["+91 98765 43210"])
let ravi = FamilyProfile(id: 2, name: "Ravi Kumar", relationship: "Me", ids: [PersonID(label: "Aadhaar", number: "1234 5678 9012")])
let ravindra = FamilyProfile(id: 3, name: "Ravindra Shah", relationship: "Uncle")

final class PersonMatcherTests: XCTestCase {
    let matcher = PersonMatcher(people: [amma, ravi, ravindra])

    func decided(_ text: String, file: String = "doc.pdf") -> Int64? {
        if case .person(let id, _) = matcher.decide(fileName: file, text: text) { return id }
        return nil
    }

    func testProfilesKeepOnlyLastFourOfIDs() {
        XCTAssertEqual(amma.ids.map(\.last4), ["234F", "6789"])
        XCTAssertEqual(ravi.ids.first?.last4, "9012")
        XCTAssertFalse(amma.aiSummary.contains("234F"))
        XCTAssertFalse(amma.aiSummary.contains("example.com"))
    }

    func testNamesAndAliases() {
        XCTAssertEqual(decided("Patient name: LAKSHMI RAMAN, age 62"), 1)
        XCTAssertEqual(decided("Gift for Amma from the kids, dated last week", file: "card.pdf"), nil, "a nickname alone is a hint, not proof")
        XCTAssertEqual(decided("Dear Amma, your policy is renewed", file: "Amma insurance.pdf"), nil)
        if case .ambiguous(let ids) = matcher.decide(fileName: "x.pdf", text: "Amma") { XCTAssertEqual(ids, [1]) } else { XCTFail() }
        XCTAssertEqual(decided("Account holder Ravindra Shah"), 3)
    }

    func testWholeWordsOnly() {
        // "Ravi" must not match inside "Ravindra" or "Bravi".
        let s = matcher.scores(fileName: "x.pdf", text: "Ravindra Shah and Bravis Ltd")
        XCTAssertNil(s.first { $0.personID == 2 })
        XCTAssertFalse(PersonMatcher.containsWord("ravi", in: "ravindra"))
        XCTAssertTrue(PersonMatcher.containsWord("ravi", in: "to: ravi, kumar"))
        XCTAssertTrue(PersonMatcher.containsWord("ravi kumar", in: "mr. ravi kumar."))
    }

    func testDateOfBirthFormats() {
        for t in ["DOB: 05/03/1962", "Date of birth 05-03-1962", "born 1962-03-05", "DOB 5 March 1962", "05 Mar 1962",
                  "March 5, 1962", "05.03.1962"] {
            XCTAssertEqual(matcher.scores(fileName: "x", text: t).first?.personID, 1, t)
        }
        XCTAssertTrue(matcher.scores(fileName: "x", text: "DOB 06/03/1962").isEmpty)
    }

    func testIDsNeedTheKeywordNearby() {
        XCTAssertEqual(decided("PAN: ABCDE1234F"), 1)
        XCTAssertEqual(decided("Account No: XXXXXXXX6789 statement"), 1)
        XCTAssertEqual(decided("Aadhaar number 1234 5678 9012"), 2)
        XCTAssertEqual(decided("Your VID is XXXX XXXX 9012"), 2)
        // The same digits without an ID word nearby are not evidence.
        XCTAssertTrue(matcher.scores(fileName: "x", text: "Invoice total 6789 rupees").isEmpty)
    }

    func testEmailAndPhone() {
        XCTAssertEqual(decided("Sent to LAKSHMI@example.com"), 1)
        XCTAssertEqual(decided("Mobile: 98765-43210"), 1)
    }

    func testAmbiguousAndNone() {
        let twoRavis = PersonMatcher(people: [ravi, FamilyProfile(id: 4, name: "Ravi Iyer")])
        if case .ambiguous(let ids) = twoRavis.decide(fileName: "x", text: "Hi Ravi") { XCTAssertEqual(Set(ids), [2, 4]) }
        else { XCTFail("expected ambiguous") }
        XCTAssertEqual(matcher.decide(fileName: "x", text: "Electricity bill for flat 4B"), .none)
    }
}

/// Answers a fixed person when asked, and records whether it was asked about people.
final class FakeAIClassifier: TopicClassifier, @unchecked Sendable {
    let engineName = "Fake AI"
    var answer: String?
    var askedAboutPeople = 0
    init(answer: String?) { self.answer = answer }
    func suggest(fileName: String, text: String, topics: [String]) async throws -> TopicSuggestion {
        TopicSuggestion(topic: "Medical", summary: "s", confidence: 0.9, engine: engineName)
    }
    func suggest(fileName: String, text: String, topics: [String], people: [FamilyProfile]) async throws -> TopicSuggestion {
        var s = try await suggest(fileName: fileName, text: text, topics: topics)
        if !people.isEmpty { askedAboutPeople += 1; s.person = answer }
        return s
    }
}

final class DocumentsByPersonTests: XCTestCase {
    func testAIOnlyAskedWhenRulesAreUnsure() async throws {
        let t = TempDir()
        t.write("a.txt", "Patient Lakshmi Raman blood report")
        t.write("b.txt", "Report for Amma")
        let ai = FakeAIClassifier(answer: "Lakshmi Raman")
        let org = DocumentOrganizer(classifier: ai, people: [amma, ravi], peopleVersion: 1)
        func file(_ n: String) -> IndexedFile {
            IndexedFile(path: "\(t.path)/\(n)", root: t.path, size: 1, modified: Date(), sha256: "", kind: .document)
        }
        let a = await org.analyze(file("a.txt"))
        XCTAssertEqual(a.personID, 1)
        XCTAssertEqual(a.personSource, .rules)
        XCTAssertEqual(ai.askedAboutPeople, 0)
        let b = await org.analyze(file("b.txt"))
        XCTAssertEqual(b.personID, 1)
        XCTAssertEqual(b.personSource, .ai)
        XCTAssertEqual(ai.askedAboutPeople, 1)

        // An answer that is not a profile name is ignored.
        ai.answer = "Shared/Unknown"
        let unknown = await org.analyze(file("b.txt"))
        XCTAssertNil(unknown.personID)
        // The keyword engine never guesses from a nickname alone.
        let kw = DocumentOrganizer(classifier: KeywordClassifier(), people: [amma], peopleVersion: 1)
        let keywordOnly = await kw.analyze(file("b.txt"))
        XCTAssertNil(keywordOnly.personID)
    }

    func testProfileChangeSendsDocumentsBackForMatching() async throws {
        let t = TempDir()
        t.write("Docs/statement.txt", "Account statement for Ravi Kumar")
        t.write("Docs/bill.txt", "Electricity bill")
        let index = try FileIndex.inMemory()
        try scanFully(Scanner(index: index), t.url)
        var org = DocumentOrganizer(classifier: KeywordClassifier(), people: [], peopleVersion: index.peopleVersion)
        while try await org.analyzeQueued(index: index, limit: 10) > 0 {}
        XCTAssertTrue(try index.analyses().values.allSatisfy { $0.personID == nil })
        XCTAssertEqual(try index.pendingPersonMatchCount(), 0)

        // Adding a family member re-matches the documents already read (without reading topics again).
        var r = ravi; r.id = 0
        let saved = try index.saveProfile(r)
        XCTAssertEqual(try index.pendingPersonMatchCount(), 2)
        XCTAssertEqual(try index.pendingAnalysisCount(), 0)
        org = DocumentOrganizer(classifier: KeywordClassifier(), people: try index.profiles(), peopleVersion: index.peopleVersion)
        while try await org.analyzeQueued(index: index, limit: 10) > 0 {}
        XCTAssertEqual(try index.pendingPersonMatchCount(), 0)
        let analyses = try index.analyses()
        XCTAssertEqual(analyses["\(t.path)/Docs/statement.txt"]?.personID, saved.id)
        XCTAssertNil(analyses["\(t.path)/Docs/bill.txt"]?.personID)

        // The user's own choice is not overwritten by later profile changes.
        try index.setPerson(nil, source: PersonSource.user.rawValue, forDocument: "\(t.path)/Docs/statement.txt")
        try index.saveProfile(saved)
        XCTAssertEqual(try index.pendingPersonMatchCount(), 1)
    }

    func testProfilesAreStoredWithLastFourOnly() throws {
        let index = try FileIndex.inMemory()
        var p = FamilyProfile(name: " Ravi Kumar ", aliases: ["", "Ravi"])
        var pid = PersonID(label: "Passport", number: "")
        pid.last4 = "Z1234567"
        p.ids = [pid, PersonID(label: "Driver's license", number: "")]  // assigned directly; the empty row is dropped
        let saved = try index.saveProfile(p)
        XCTAssertGreaterThan(saved.id, 0)
        let loaded = try XCTUnwrap(try index.profile(id: saved.id))
        XCTAssertEqual(loaded.name, "Ravi Kumar")
        XCTAssertEqual(loaded.aliases, ["Ravi"])
        XCTAssertEqual(loaded.ids.map(\.label), ["Passport"])
        XCTAssertEqual(loaded.ids.first?.last4, "4567")
        let raw = try index.db.query("SELECT profile FROM people").first?.string("profile") ?? ""
        XCTAssertFalse(raw.contains("Z123"))
        try index.deleteProfile(id: saved.id)
        XCTAssertTrue(try index.profiles().isEmpty)
    }

    func testLayoutsAndTagsInPlan() {
        let f = IndexedFile(path: "/d/a.pdf", root: "/d", size: 1, modified: Date(), sha256: "s", kind: .document)
        let s = DocumentSuggestion(file: f, suggestion: TopicSuggestion(topic: "Tax", summary: "", confidence: 1, engine: "t"),
                                   chosenTopic: "Tax", approved: true, chosenPersonID: 1)
        let names: [Int64: String] = [1: "Amma"]
        XCTAssertEqual(DocumentOrganizer.plan([s], libraryRoot: "/lib", layout: .personTopic, personNames: names).first?.to, "/lib/Amma/Tax/a.pdf")
        XCTAssertEqual(DocumentOrganizer.plan([s], libraryRoot: "/lib", layout: .topicPerson, personNames: names).first?.to, "/lib/Tax/Amma/a.pdf")
        var nobody = s; nobody.chosenPersonID = nil
        XCTAssertEqual(DocumentOrganizer.plan([nobody], libraryRoot: "/lib", layout: .personTopic).first?.to, "/lib/Shared/Tax/a.pdf")
        XCTAssertEqual(DocumentOrganizer.plan([s], libraryRoot: "/lib", personNames: names, tagInFinder: true).first?.addTags, ["Tax", "Amma"])
        // Files already in a person/topic folder count as sorted.
        let sorted = IndexedFile(path: "/lib/Amma/Tax/a.pdf", root: "/lib", size: 1, modified: Date(), sha256: "s", kind: .document)
        XCTAssertTrue(DocumentOrganizer.isSorted(sorted, libraryRoot: "/lib", topics: Topics.defaults))
    }

    func testFinderTagsAreUndone() throws {
        let t = TempDir()
        t.write("in/a.pdf", "x")
        let index = try FileIndex.inMemory()
        try scanFully(Scanner(index: index), t.url)
        let src = "\(t.path)/in/a.pdf"
        try FinderTags.set(["Keep"], on: src)
        let mover = FileMover(index: index)
        let dest = "\(t.path)/lib/Tax/Amma/a.pdf"
        let report = try mover.apply([PlannedMove(from: src, to: dest, addTags: ["Tax", "Amma"])])
        XCTAssertEqual(report.moved, 1)
        XCTAssertEqual(report.tagged, 1)
        XCTAssertEqual(FinderTags.get(dest), ["Keep", "Tax", "Amma"])

        XCTAssertEqual(try mover.undo(batch: report.batch), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: src))
        XCTAssertEqual(FinderTags.get(src), ["Keep"])

        // Tag-only change (no move) is undoable too.
        let r2 = try mover.apply([PlannedMove(from: src, to: src, addTags: ["Amma"])])
        XCTAssertEqual(FinderTags.get(src), ["Keep", "Amma"])
        XCTAssertEqual(try mover.recentBatches().first?.batch, r2.batch)
        try mover.undo(batch: r2.batch)
        XCTAssertEqual(FinderTags.get(src), ["Keep"])
    }
}

/// In-memory stand-in for Apple's FaceGroupAnalyzer: each photo's content is "face:<who>,<who>".
final class FakeFaceGrouping: FaceGrouping, @unchecked Sendable {
    var faces: [String: DetectedFace] = [:]
    /// Prefix for entity ids; change it to simulate re-clustering with new ids.
    var entityPrefix = "E"
    var clusterCalls = 0

    func addPhotos(_ photos: [(path: String, url: URL)]) async throws -> [String: [DetectedFace]] {
        var out: [String: [DetectedFace]] = [:]
        for p in photos {
            let text = (try? String(contentsOf: p.url, encoding: .utf8)) ?? ""
            let who = text.replacingOccurrences(of: "face:", with: "").split(separator: ",").map(String.init)
            out[p.path] = who.enumerated().map { i, w in
                let f = DetectedFace(faceID: "\(p.path)#\(i)|\(w)", path: p.path, entityID: nil,
                                     bounds: CGRect(x: 0.1 * Double(i), y: 0.1, width: 0.2, height: 0.2))
                faces[f.faceID] = f
                return f
            }
        }
        return out
    }

    func removePhotos(_ paths: [String]) async throws { faces = faces.filter { !paths.contains($0.value.path) } }

    func cluster() async throws {
        clusterCalls += 1
        for (id, var f) in faces {
            f.entityID = entityPrefix + (id.split(separator: "|").last.map(String.init) ?? "?")
            faces[id] = f
        }
    }

    func allFaces() async throws -> [DetectedFace] { Array(faces.values) }
}

final class FaceTests: XCTestCase {
    func makeLibrary(_ t: TempDir) throws -> (FileIndex, FakeFaceGrouping, FaceScanner) {
        t.write("p/1.jpg", "face:amma,ravi")
        t.write("p/2.jpg", "face:amma")
        t.write("p/3.jpg", "face:ravi")
        t.write("p/4.jpg", "face:")
        let index = try FileIndex.inMemory()
        try scanFully(Scanner(index: index), t.url)
        let engine = FakeFaceGrouping()
        return (index, engine, FaceScanner(store: FaceStore(index: index), engine: engine))
    }

    func testQueueThenClusterThenResume() async throws {
        let t = TempDir()
        let (index, engine, scanner) = try makeLibrary(t)
        let store = FaceStore(index: index)
        XCTAssertEqual(try store.pendingCount(), 4)
        let first = try await scanner.step(limit: 3)
        XCTAssertEqual(first, 3)
        XCTAssertEqual(try store.pendingCount(), 1)
        // A new scanner (after a restart) carries on with the remaining photo, then clusters once.
        let again = FaceScanner(store: FaceStore(index: index), engine: engine)
        let second = try await again.step(limit: 3)
        XCTAssertEqual(second, 1)
        let clustered = try await again.step(limit: 3)
        XCTAssertEqual(clustered, 1)
        XCTAssertEqual(engine.clusterCalls, 1)
        let idle = try await again.step(limit: 3)
        XCTAssertEqual(idle, 0)
        let groups = try store.groups()
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.map { $0.photoPaths.count }.sorted(), [2, 2])
    }

    func testNamesSurviveReclusteringAndMerge() async throws {
        let t = TempDir()
        let (index, engine, scanner) = try makeLibrary(t)
        while try await scanner.step(limit: 10) > 0 {}
        let store = FaceStore(index: index)
        let ammaGroup = try XCTUnwrap(try store.groups().first { $0.entityIDs == ["Eamma"] })
        let ammaID = try index.saveProfile(FamilyProfile(name: "Amma")).id
        try store.assign(ammaGroup, to: ammaID)
        XCTAssertEqual(try store.groups().first { $0.personID == ammaID }?.photoPaths.count, 2)

        // The analyzer re-clusters and hands out new group ids; a new photo of Amma arrives.
        t.write("p/5.jpg", "face:amma")
        try scanFully(Scanner(index: index), t.url)
        engine.entityPrefix = "X"
        _ = try await scanner.step(limit: 10)      // the new photo
        try await engine.cluster()                 // full re-cluster with new ids
        try store.replaceAll(try await engine.allFaces())
        let named = try XCTUnwrap(try store.groups().first { $0.personID == ammaID })
        XCTAssertEqual(named.entityIDs, ["Xamma"])
        XCTAssertEqual(named.photoPaths.count, 3, "the new photo joins the named group by majority")

        // Merge the "ravi" group into Amma (as if the analyzer had split one person in two).
        let raviGroup = try XCTUnwrap(try store.groups().first { $0.personID == nil })
        try store.merge(raviGroup, into: named, personID: ammaID)
        let merged = try store.groups()
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].photoPaths.count, 4)

        // "Not this person" removes one face for good.
        let wrong = try XCTUnwrap(merged[0].faces.first { $0.path.hasSuffix("3.jpg") })
        try store.exclude(faceID: wrong.faceID)
        XCTAssertEqual(try store.groups().first { $0.personID == ammaID }?.photoPaths.count, 3)
        let byPhoto = try store.peopleByPhoto(names: [ammaID: "Amma"])
        XCTAssertEqual(byPhoto["\(t.path)/p/1.jpg"], ["Amma"])
        XCTAssertNil(byPhoto["\(t.path)/p/3.jpg"])
    }

    func testFaceThumbnailCropMath() {
        // Bounds are normalised with a top-left origin; a nil image simply gives no thumbnail.
        XCTAssertNil(FaceEngines.faceThumbnail(DetectedFace(faceID: "f", path: "/nonexistent.jpg", entityID: nil,
                                                            bounds: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2))))
    }
}

final class CleanupTests: XCTestCase {
    let now = date(2026, 12, 7)

    func testClassify() {
        let old = now.addingTimeInterval(-40 * 86_400), recent = now.addingTimeInterval(-5 * 86_400)
        let ancient = now.addingTimeInterval(-400 * 86_400)
        XCTAssertEqual(CleanupScanner.classify(name: "Zoom.pkg", modified: old, lastOpened: nil, now: now), .oldInstaller)
        XCTAssertNil(CleanupScanner.classify(name: "Zoom.dmg", modified: recent, lastOpened: nil, now: now))
        XCTAssertEqual(CleanupScanner.classify(name: "Screenshot 2026-12-01 at 10.00.00.png", modified: recent, lastOpened: nil, now: now), .screenshot)
        XCTAssertEqual(CleanupScanner.classify(name: "notes.txt", modified: ancient, lastOpened: nil, now: now), .untouched)
        XCTAssertNil(CleanupScanner.classify(name: "notes.txt", modified: ancient, lastOpened: recent, now: now), "opened recently")
        XCTAssertNil(CleanupScanner.classify(name: "screenshot-ideas.txt", modified: recent, lastOpened: nil, now: now))
    }

    func testScanAndPlans() throws {
        let t = TempDir()
        func make(_ name: String, daysOld: Double) {
            let u = t.write("Downloads/\(name)", "data")
            let d = now.addingTimeInterval(-daysOld * 86_400)
            try! FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: u.path)
        }
        make("Old.dmg", daysOld: 60)
        make("New.zip", daysOld: 2)
        make("Screenshot 2026-11-30 at 09.00.00.png", daysOld: 7)
        make("report.pdf", daysOld: 500)
        let found = CleanupScanner().scan(folders: [t.url.appendingPathComponent("Downloads")], now: now)
        XCTAssertEqual(Set(found.map(\.name)), ["Old.dmg", "Screenshot 2026-11-30 at 09.00.00.png", "report.pdf"])

        let review = CleanupScanner.reviewMoves(found, reviewRoot: "/r")
        XCTAssertTrue(review.contains { $0.to == "/r/Cleanup/Old installers and archives/Old.dmg" })
        let lib = CleanupScanner.libraryMoves(found, photoRoot: "/lib/Photos", documentRoot: "/lib/Documents")
        XCTAssertEqual(lib.count, 2, "installers are never sorted into the library")
        XCTAssertTrue(lib.contains { $0.to == "/lib/Photos/Screenshots/2026/Screenshot 2026-11-30 at 09.00.00.png" })
        XCTAssertTrue(lib.contains { $0.to == "/lib/Documents/\(Topics.needsYourCall)/report.pdf" })
    }

    func testAllKindDuplicatesAndSpace() {
        func doc(_ p: String, _ sha: String, _ size: Int64, _ kind: FileKind = .document) -> IndexedFile {
            IndexedFile(path: p, root: "/r", size: size, modified: Date(), sha256: sha, kind: kind)
        }
        let files = [doc("/r/a.pdf", "x", 100), doc("/r/copy/a.pdf", "x", 100), doc("/r/v.mov", "v", 5000, .video),
                     doc("/r/b/v.mov", "v", 5000, .video), doc("/r/pending.pdf", "", 10), doc("/r/pending2.pdf", "", 10),
                     photo("p.jpg", sha: "p", size: 300), photo("q/p.jpg", sha: "p", size: 300)]
        let groups = DuplicateFinder().findAllGroups(in: files)
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(Set(groups.map(\.fileKind)), [.document, .video, .photo])
        XCTAssertEqual(groups.first?.fileKind, .video, "biggest savings first")
        XCTAssertEqual(groups.first { $0.fileKind == .document }?.keep.path, "/r/a.pdf")

        let cleanup = [CleanupCandidate(path: "/d/x.dmg", kind: .oldInstaller, size: 1000, modified: Date(), lastOpened: nil),
                       CleanupCandidate(path: "/r/copy/a.pdf", kind: .untouched, size: 100, modified: Date(), lastOpened: nil)]
        let r = SpaceReport.make(files: files, duplicates: groups, cleanup: cleanup)
        XCTAssertEqual(r.documents, 220)
        XCTAssertEqual(r.videos, 10000)
        XCTAssertEqual(r.photos, 600)
        XCTAssertEqual(r.installers, 1000)
        XCTAssertEqual(r.duplicateBytes, 5400)
        XCTAssertEqual(r.freeable, 6400, "a file both duplicate and clean-up candidate is counted once")
        XCTAssertEqual(r.largestFiles.first?.size, 5000)
        XCTAssertEqual(r.largestFolders.first?.path, "/r")
    }

    func testPlanSummary() {
        var moves = (0..<214).map { PlannedMove(from: "/Users/me/Downloads/IMG_\($0).jpg", to: "/lib/Photos/2024/2024-03/IMG_\($0).jpg") }
        moves += (0..<12).map { PlannedMove(from: "/d/x\($0).pdf", to: "/d/Bank Statement \($0).pdf") }
        moves += (0..<40).map { PlannedMove(from: "/e/doc\($0).pdf", to: "/e/doc\($0).pdf", addTags: ["Amma"]) }
        let s = PlanSummary.make(moves, libraryRoot: "/lib")
        XCTAssertEqual(s.headline, "Move 214 photos from Downloads to Photos/2024 · Rename 12 files · Tag 40 files with Amma")
        XCTAssertEqual(s.moveCount, 214)
        XCTAssertEqual(s.renameCount, 12)
        XCTAssertEqual(s.tagCount, 40)
        XCTAssertEqual(PlanSummary.make([]).lines, ["Nothing to change"])
    }
}

final class MigrationV3Tests: XCTestCase {
    func testUpgradesVersion2Index() throws {
        let data = TempDir()
        let path = data.url.appendingPathComponent("index.sqlite").path
        do {
            let old = try SQLiteDatabase(path: path)
            try old.execute("""
            CREATE TABLE files (
                path TEXT PRIMARY KEY, root TEXT NOT NULL, size INTEGER NOT NULL, modified REAL NOT NULL,
                sha256 TEXT NOT NULL, kind TEXT NOT NULL, captured REAL, width INTEGER, height INTEGER,
                lat REAL, lon REAL, camera TEXT, phash INTEGER, seen REAL NOT NULL, fingerprinted REAL)
            """)
            try old.execute("""
            CREATE TABLE doc_analysis (
                path TEXT PRIMARY KEY, modified REAL NOT NULL, topic TEXT NOT NULL, summary TEXT NOT NULL,
                confidence REAL NOT NULL, engine TEXT NOT NULL, suggested_name TEXT, analyzed_at REAL NOT NULL)
            """)
            try old.execute("INSERT INTO files (path, root, size, modified, sha256, kind, seen, fingerprinted) VALUES (?,?,?,?,?,?,?,?)",
                            ["/r/a.pdf", "/r", 10, 1000.0, "abc", "document", 2000.0, 2000.0])
            try old.execute("INSERT INTO files (path, root, size, modified, sha256, kind, seen) VALUES (?,?,?,?,?,?,?)",
                            ["/r/b.jpg", "/r", 10, 1000.0, "", "photo", 2000.0])
            try old.execute("INSERT INTO doc_analysis VALUES (?,?,?,?,?,?,?,?)",
                            ["/r/a.pdf", 1000.0, "Tax", "Form 16", 0.9, "Keywords", nil, 3000.0])
            try old.execute("PRAGMA user_version=2")
        }
        let index = try FileIndex(path: path)
        XCTAssertEqual(index.schemaVersion, FileIndex.currentSchemaVersion)
        // Existing work is kept: the fingerprint queue and the AI's reading.
        XCTAssertEqual(try index.pendingFingerprintCount(), 1)
        XCTAssertEqual(try index.pendingAnalysisCount(), 0)
        let a = try XCTUnwrap(try index.analyses()["/r/a.pdf"])
        XCTAssertEqual(a.suggestion.topic, "Tax")
        XCTAssertNil(a.personID)
        // No profiles yet, so nothing waits for person matching until one is added.
        XCTAssertEqual(try index.pendingPersonMatchCount(), 0)
        try index.saveProfile(FamilyProfile(name: "Amma"))
        XCTAssertEqual(try index.pendingPersonMatchCount(), 1)
        XCTAssertEqual(try FaceStore(index: index).pendingCount(), 0, "unfingerprinted photos wait")
    }
}
