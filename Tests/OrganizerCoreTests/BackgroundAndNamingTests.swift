import XCTest
@testable import OrganizerCore
import SQLite3

extension TempDir {
    /// Writes `bytes` bytes of pseudo-random data (so files of the same size differ).
    @discardableResult
    func writeBytes(_ rel: String, _ bytes: Int) -> URL {
        let u = url.appendingPathComponent(rel)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) in
            for i in 0..<bytes { buf[i] = UInt8.random(in: 0...255) }
        }
        try! data.write(to: u)
        return u
    }
}

final class SkipRuleTests: XCTestCase {
    func testWholeMacSkipRules() throws {
        let home = TempDir()
        // Kept
        home.write("Documents/keep.pdf", "tax")
        home.write("Documents/Library/keep2.pdf", "a folder called Library deep inside is the user's own")
        home.writeBytes("Pictures/big.jpg", 25 * 1024)
        // Skipped
        home.write("Library/Mail/attachment.pdf", "app data")
        home.write("Applications/Thing/readme.pdf", "app")
        home.write("Code/web/node_modules/pkg/docs.pdf", "dependency")
        home.write("Code/app/.git/info.txt", "git")
        home.write("Code/app/DerivedData/build.txt", "xcode")
        home.write("Documents/Caches/c.pdf", "cache")
        home.write("Documents/cache/c.pdf", "cache")
        home.write(".hidden/secret.pdf", "hidden folder")
        home.write("Documents/.hidden.pdf", "hidden file")
        home.write("Documents/Thing.app/Contents/Resources/help.pdf", "inside an app bundle")
        home.write("Pictures/Old.photoslibrary/originals/a.pdf", "inside a Photos library")
        home.write(".Trash/old.pdf", "trash")
        home.write("Backup Drive Copy/a.pdf", "the backup copy")
        home.write("Library Folder/\(ReviewFolder.name)/dup.pdf", "parked duplicate")
        home.writeBytes("Pictures/icon.png", 2 * 1024)

        let index = try FileIndex.inMemory()
        let scanner = Scanner(index: index, excludedPaths: ["\(home.path)/Backup Drive Copy"],
                              minPhotoBytes: Scanner.iconSizeLimit, homePath: home.path)
        try scanner.scan(root: home.url)
        let found = Set(try index.files().map(\.relativePath))
        XCTAssertEqual(found, ["Documents/keep.pdf", "Documents/Library/keep2.pdf", "Pictures/big.jpg"])
    }

    func testTopLevelSkipsOnDrives() {
        let s = Scanner(index: try! FileIndex.inMemory(), homePath: "/Users/me")
        XCTAssertTrue(s.shouldSkipFolder(path: "/Users/me/Library", name: "Library", isPackage: false, isHidden: false, root: "/Users/me"))
        XCTAssertTrue(s.shouldSkipFolder(path: "/Volumes/Disk/System", name: "System", isPackage: false, isHidden: false, root: "/Volumes/Disk"))
        XCTAssertTrue(s.shouldSkipFolder(path: "/Volumes/Disk/Backups.backupdb", name: "Backups.backupdb", isPackage: false, isHidden: false, root: "/Volumes/Disk"))
        XCTAssertFalse(s.shouldSkipFolder(path: "/Users/me/Documents/Library", name: "Library", isPackage: false, isHidden: false, root: "/Users/me"))
        XCTAssertFalse(s.shouldSkipFolder(path: "/Volumes/Disk/Photos", name: "Photos", isPackage: false, isHidden: false, root: "/Volumes/Disk"))
    }

    func testConfigExcludesBackupNestedRootsAndReview() {
        var c = LibraryConfig()
        c.folders = [SourceFolder(path: "/Users/me", role: .everything),
                     SourceFolder(path: "/Users/me/Pictures", role: .photos),
                     SourceFolder(path: "/Volumes/Backup/Copy", role: .backup)]
        c.libraryPath = "/Users/me/Organized"
        let ex = c.excludedPaths(whenScanning: "/Users/me")
        XCTAssertTrue(ex.contains("/Users/me/Pictures"))
        XCTAssertTrue(ex.contains("/Users/me/Organized"))
        XCTAssertTrue(ex.contains("/Volumes/Backup/Copy"))
        XCTAssertTrue(ex.contains("/Users/me/Organized/\(ReviewFolder.name)"))
        XCTAssertFalse(c.excludedPaths(whenScanning: "/Users/me/Pictures").contains("/Users/me/Pictures"))
        XCTAssertEqual(c.photoRoots, ["/Users/me", "/Users/me/Pictures"])
        XCTAssertEqual(c.documentRoots, ["/Users/me"])
    }
}

final class TwoPhaseQueueTests: XCTestCase {
    func testScanIsFastThenQueueResumesAfterRestart() async throws {
        let files = TempDir(), data = TempDir()
        files.write("Docs/hdfc bank statement.pdf", "bank statement account")
        files.write("Docs/3F2504E0-4F89-11D3-9A0C-0305E82C3301.txt", "Apollo hospital blood test report for patient")
        files.writeBytes("Photos/IMG_0001.jpg", 30 * 1024)
        let dbPath = data.url.appendingPathComponent("index.sqlite").path

        do {
            let index = try FileIndex(path: dbPath)
            let r = try Scanner(index: index).scan(root: files.url)
            // Phase 1: everything is listed at once, nothing fingerprinted or read yet.
            XCTAssertEqual(r.added, 3)
            XCTAssertEqual(try index.count(), 3)
            XCTAssertTrue(try index.files().allSatisfy { $0.sha256.isEmpty && $0.perceptualHash == nil })
            XCTAssertEqual(try index.pendingFingerprintCount(), 3)
            XCTAssertEqual(try index.pendingAnalysisCount(), 2)
            // One small batch of each, then the app quits.
            XCTAssertEqual(try Fingerprinter(index: index).fingerprintQueued(limit: 1), 1)
            let organizer = DocumentOrganizer(classifier: KeywordClassifier())
            let read = try await organizer.analyzeQueued(index: index, limit: 1)
            XCTAssertEqual(read, 1)
        }

        // "Restart": a new connection to the same file picks up where it stopped.
        let index = try FileIndex(path: dbPath)
        XCTAssertEqual(try index.pendingFingerprintCount(), 2)
        XCTAssertEqual(try index.pendingAnalysisCount(), 1)
        try Fingerprinter(index: index).fingerprintAll()
        let organizer = DocumentOrganizer(classifier: KeywordClassifier())
        while try await organizer.analyzeQueued(index: index, limit: 5) > 0 {}
        XCTAssertEqual(try index.pendingFingerprintCount(), 0)
        XCTAssertEqual(try index.pendingAnalysisCount(), 0)
        XCTAssertTrue(try index.files().allSatisfy { !$0.sha256.isEmpty })

        // Results are stored, with a name suggestion only for the meaningless name.
        let analyses = try index.analyses()
        let guid = analyses.values.first { $0.path.hasSuffix(".txt") }!
        let named = analyses.values.first { $0.path.hasSuffix("statement.pdf") }!
        XCTAssertEqual(guid.suggestion.topic, "Medical")
        XCTAssertNotNil(guid.suggestion.suggestedName)
        XCTAssertFalse(FileNames.isMeaningless(guid.suggestion.suggestedName!))
        XCTAssertNil(named.suggestion.suggestedName)

        // A changed file goes back into both queues.
        files.write("Docs/hdfc bank statement.pdf", "bank statement account, now longer")
        let r = try Scanner(index: index).scan(root: files.url)
        XCTAssertEqual(r.changed, 1)
        XCTAssertEqual(try index.pendingFingerprintCount(), 1)
        XCTAssertEqual(try index.pendingAnalysisCount(), 1)
    }

    func testDuplicatesAndBackupWaitForFingerprints() throws {
        let src = TempDir(), dst = TempDir()
        src.write("a.pdf", "same")
        src.write("b.pdf", "same")
        let index = try FileIndex.inMemory()
        try Scanner(index: index).scan(root: src.url)
        let engine = BackupEngine(index: index)
        var s = try engine.status(roots: [src.path], destRoot: dst.path)
        XCTAssertEqual(s.waitingForFingerprint, 2)
        XCTAssertEqual(try engine.run(roots: [src.path], destRoot: dst.path).copied, 0)

        let unhashed = [photo("x.jpg", sha: ""), photo("y.jpg", sha: "")]
        XCTAssertTrue(DuplicateFinder().findGroups(in: unhashed).isEmpty)

        try Fingerprinter(index: index).fingerprintAll()
        s = try engine.status(roots: [src.path], destRoot: dst.path)
        XCTAssertEqual(s.waitingForFingerprint, 0)
        XCTAssertEqual(try engine.run(roots: [src.path], destRoot: dst.path).copied, 2)
    }

    func testMissingFileLeavesQueue() throws {
        let t = TempDir()
        t.write("gone.pdf", "x")
        let index = try FileIndex.inMemory()
        try Scanner(index: index).scan(root: t.url)
        try FileManager.default.removeItem(at: t.url.appendingPathComponent("gone.pdf"))
        XCTAssertEqual(try Fingerprinter(index: index).fingerprintQueued(limit: 10), 1)
        XCTAssertEqual(try index.count(), 0)
    }
}

final class MigrationTests: XCTestCase {
    func testUpgradesVersion1Index() throws {
        let data = TempDir()
        let path = data.url.appendingPathComponent("index.sqlite").path
        // The schema written by the first version of the app, with one fingerprinted file.
        do {
            let old = try SQLiteDatabase(path: path)
            try old.execute("""
            CREATE TABLE files (
                path TEXT PRIMARY KEY, root TEXT NOT NULL, size INTEGER NOT NULL, modified REAL NOT NULL,
                sha256 TEXT NOT NULL, kind TEXT NOT NULL, captured REAL, width INTEGER, height INTEGER,
                lat REAL, lon REAL, camera TEXT, phash INTEGER, seen REAL NOT NULL)
            """)
            try old.execute("""
            CREATE TABLE backups (
                path TEXT NOT NULL, dest_root TEXT NOT NULL, dest_path TEXT NOT NULL, sha256 TEXT NOT NULL,
                copied_at REAL NOT NULL, verified_at REAL NOT NULL, PRIMARY KEY (path, dest_root))
            """)
            try old.execute("INSERT INTO files (path, root, size, modified, sha256, kind, phash, seen) VALUES (?,?,?,?,?,?,?,?)",
                            ["/r/a.jpg", "/r", 100, 1000.0, "abc", "photo", 42, 2000.0])
            try old.execute("INSERT INTO files (path, root, size, modified, sha256, kind, seen) VALUES (?,?,?,?,?,?,?)",
                            ["/r/b.pdf", "/r", 100, 1000.0, "def", "document", 2000.0])
        }

        let index = try FileIndex(path: path)
        XCTAssertEqual(index.schemaVersion, FileIndex.currentSchemaVersion)
        // Old rows were fingerprinted during the old scan: they do not go back into that queue...
        XCTAssertEqual(try index.pendingFingerprintCount(), 0)
        let a = try index.file(at: "/r/a.jpg")
        XCTAssertEqual(a?.sha256, "abc")
        XCTAssertEqual(a?.perceptualHash, 42)
        // ...but documents have never been read by the background AI.
        XCTAssertEqual(try index.pendingAnalysisCount(), 1)
        // Opening again is a no-op.
        XCTAssertEqual(try FileIndex(path: path).count(), 2)
    }

    func testOldConfigStillLoads() throws {
        let json = """
        {"folders":[{"path":"/Users/me/Pictures","role":"photos"}],"organizeMode":"libraryFolder",
         "photoLayout":"byYear","eventGapHours":8,"topics":["Tax"],"autoBackupWhenDriveConnected":true,
         "eventNames":{},"setupComplete":true}
        """
        let c = try JSONDecoder().decode(LibraryConfig.self, from: Data(json.utf8))
        XCTAssertTrue(c.isSetUp)
        XCTAssertEqual(c.topics, ["Tax"])
        XCTAssertFalse(c.backgroundPaused)
        XCTAssertFalse(c.renamePhotosByDate)
        // And round-trips with the new keys.
        var d = c; d.backgroundPaused = true
        XCTAssertTrue(try JSONDecoder().decode(LibraryConfig.self, from: JSONEncoder().encode(d)).backgroundPaused)
    }
}

final class FileNameTests: XCTestCase {
    func testMeaninglessNames() {
        let meaningless = [
            "3F2504E0-4F89-11D3-9A0C-0305E82C3301.pdf", "3f2504e04f8911d39a0c0305e82c3301.docx",
            "a94a8fe5ccb19ba61c4c0873d391e987982fbbd3.jpg", "20240312093011.pdf", "1234567890.pdf",
            "IMG_1234.HEIC", "IMG_1234 2.JPG", "DSC_0001.NEF", "DSCN0042.jpg", "P1010001.JPG", "PXL_20240312_123456789.jpg",
            "MVIMG_20240101_101010.jpg", "GOPR0123.MP4", "Screenshot 2024-03-12 at 10.22.11 AM.png",
            "Screen Shot 2019-01-01 at 9.00.00 PM.png", "Scan 12.pdf", "scan0001.pdf", "document(3).pdf", "Document 2.docx",
            "download.pdf", "download (1).pdf", "untitled.txt", "Untitled 3.rtf", "IMG-20240101-WA0001.jpg",
            "WhatsApp Image 2024-01-01 at 10.10.10.jpeg", "attachment.pdf", "file_1.pdf", "copy of scan.pdf",
        ]
        for n in meaningless { XCTAssertTrue(FileNames.isMeaningless(n), n) }

        let meaningful = [
            "HDFC_statement_Mar.pdf", "Form16_FY2023-24.pdf", "Passport.pdf", "CV 2024.pdf", "Goa trip.jpg",
            "2024-03 HDFC Bank Statement.pdf", "Electricity bill.pdf", "Tax.pdf", "IMG_1234 beach.jpg", "Resume - Prasath.docx",
        ]
        for n in meaningful { XCTAssertFalse(FileNames.isMeaningless(n), n) }
    }

    func testSanitize() {
        XCTAssertEqual(FileNames.sanitize("2024/03: HDFC  Statement", keepingExtensionOf: "x.pdf"), "2024-03- HDFC Statement.pdf")
        XCTAssertEqual(FileNames.sanitize("Bank Statement.pdf", keepingExtensionOf: "x.pdf"), "Bank Statement.pdf")
        XCTAssertEqual(FileNames.sanitize("..hidden", keepingExtensionOf: "x.txt"), "hidden.txt")
        XCTAssertEqual(FileNames.sanitize("   ", keepingExtensionOf: "x.txt"), "x.txt")
        XCTAssertEqual(FileNames.sanitize("tab\there\nnewline", keepingExtensionOf: "a.md"), "tab here newline.md")
        let long = String(repeating: "word ", count: 40)
        let out = FileNames.sanitize(long, keepingExtensionOf: "a.pdf")
        XCTAssertLessThanOrEqual((out as NSString).deletingPathExtension.count, FileNames.maxStemLength)
        XCTAssertTrue(out.hasSuffix("word.pdf"))
    }

    func testKeywordFallbackName() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.date(from: DateComponents(year: 2024, month: 3, day: 5))!
        let n = FileNames.documentName(date: d, topic: "Finance", text: "HDFC Bank ACCOUNT STATEMENT for the period",
                                       originalName: "3F2504E0-4F89-11D3-9A0C-0305E82C3301.pdf", calendar: cal)
        XCTAssertEqual(n, "2024-03-05 Finance HDFC Bank Account Statement Period.pdf")
    }

    func testPhotoNameFromCaptureDate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.date(from: DateComponents(year: 2024, month: 12, day: 22, hour: 18, minute: 14, second: 5))!
        XCTAssertEqual(FileNames.photoName(for: photo("IMG_4821.HEIC", date: d), calendar: cal), "2024-12-22 18.14.05.heic")
        XCTAssertNil(FileNames.photoName(for: photo("Goa beach.jpg", date: d), calendar: cal))
        XCTAssertNil(FileNames.photoName(for: photo("IMG_1.jpg"), calendar: cal)) // no capture date

        // Off by default; when on, two photos from the same second do not collide.
        let a = photo("IMG_1.HEIC", date: d), b = photo("IMG_2.HEIC", date: d)
        XCTAssertEqual(PhotoOrganizer.plan([a], layout: .byYear, libraryRoot: "/lib", calendar: cal).first?.to, "/lib/2024/2024-12/IMG_1.HEIC")
        let renamed = PhotoOrganizer.plan([a, b], layout: .byYear, libraryRoot: "/lib", renameByDate: true, calendar: cal).map(\.to)
        XCTAssertEqual(renamed, ["/lib/2024/2024-12/2024-12-22 18.14.05.heic", "/lib/2024/2024-12/2024-12-22 18.14.05 (2).heic"])
    }

    func testRenamePlanNeverCollides() throws {
        let t = TempDir()
        t.write("lib/Finance/Bank Statement.pdf", "already there")
        func doc(_ name: String) -> DocumentSuggestion {
            let f = IndexedFile(path: "\(t.path)/in/\(name)", root: "\(t.path)/in", size: 1, modified: Date(), sha256: "s", kind: .document)
            return DocumentSuggestion(file: f, suggestion: TopicSuggestion(topic: "Finance", summary: "", confidence: 1, engine: "t"),
                                      chosenTopic: "Finance", approved: true, newName: "Bank Statement", renameApproved: true)
        }
        let moves = DocumentOrganizer.plan([doc("1a2b3c4d5e6f7a8b.pdf"), doc("9f8e7d6c5b4a3a2b.pdf")], libraryRoot: "\(t.path)/lib")
        XCTAssertEqual(moves.map { ($0.to as NSString).lastPathComponent }, ["Bank Statement (2).pdf", "Bank Statement (3).pdf"])
    }

    func testSuggestionOnlyOffersRenameForMeaninglessNames() {
        let s = TopicSuggestion(topic: "Tax", summary: "", confidence: 0.9, engine: "t", suggestedName: "2024 Form 16")
        func file(_ n: String) -> IndexedFile { IndexedFile(path: "/d/\(n)", root: "/d", size: 1, modified: Date(), sha256: "", kind: .document) }
        let a = DocumentSuggestion.from(file("scan0001.pdf"), analysis: DocumentAnalysis(path: "/d/scan0001.pdf", fileModified: Date(), suggestion: s))
        XCTAssertEqual(a.newName, "2024 Form 16.pdf")
        XCTAssertTrue(a.renameApproved)
        let b = DocumentSuggestion.from(file("Form16.pdf"), analysis: DocumentAnalysis(path: "/d/Form16.pdf", fileModified: Date(), suggestion: s))
        XCTAssertNil(b.newName)
        XCTAssertEqual(b.finalName, "Form16.pdf")
    }
}

final class MoveAndRenameUndoTests: XCTestCase {
    func testOneUndoRestoresFolderAndName() async throws {
        let t = TempDir()
        t.write("in/3F2504E0-4F89-11D3-9A0C-0305E82C3301.pdf", "bank statement account")
        let index = try FileIndex.inMemory()
        try scanFully(Scanner(index: index), t.url)
        let organizer = DocumentOrganizer(classifier: KeywordClassifier())
        _ = try await organizer.analyzeQueued(index: index, limit: 10)

        let original = "\(t.path)/in/3F2504E0-4F89-11D3-9A0C-0305E82C3301.pdf"
        let file = try XCTUnwrap(try index.file(at: original))
        var s = DocumentSuggestion.from(file, analysis: try XCTUnwrap(try index.analyses()[original]))
        s.chosenTopic = "Finance"; s.approved = true
        s.newName = "2024-03 HDFC Bank Statement"; s.renameApproved = true

        let lib = "\(t.path)/lib"
        let moves = DocumentOrganizer.plan([s], libraryRoot: lib)
        XCTAssertEqual(moves.map(\.to), ["\(lib)/Finance/2024-03 HDFC Bank Statement.pdf"])
        let mover = FileMover(index: index)
        let report = try mover.apply(moves)
        XCTAssertEqual(report.moved, 1)
        let renamed = "\(lib)/Finance/2024-03 HDFC Bank Statement.pdf"
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed))
        XCTAssertNotNil(try index.file(at: renamed))
        XCTAssertNotNil(try index.analyses()[renamed], "the AI's reading follows the file")

        XCTAssertEqual(try mover.undo(batch: report.batch), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamed))
        XCTAssertNotNil(try index.file(at: original))
        XCTAssertEqual(try index.pendingAnalysisCount(), 0, "undo does not make the AI read it again")
    }
}
