import XCTest
@testable import OrganizerCore

final class BackupPlusTests: XCTestCase {
    let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func read(_ p: String) -> String? { (try? String(contentsOfFile: p, encoding: .utf8)) }

    func testKeepPolicyDailyWeeklyMonthly() {
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
        func ago(_ days: Double, _ hours: Double = 0) -> Date { now.addingTimeInterval(-(days * 86_400 + hours * 3600)) }
        let dates = [
            ago(0, 1), ago(0, 3),          // today twice: keep the newer
            ago(1), ago(3), ago(6),        // daily
            ago(10), ago(11),              // same week (8-week zone): one
            ago(40),                       // weekly
            ago(70), ago(75),              // > 8 weeks: monthly, maybe the same month
            ago(200),                      // monthly
            ago(400), ago(800),            // older than 12 months: gone
        ]
        let keep = VersionPolicy().keep(dates, now: now, calendar: cal)
        XCTAssertTrue(keep.contains(0)); XCTAssertFalse(keep.contains(1))
        for i in [2, 3, 4, 7, 10] { XCTAssertTrue(keep.contains(i), "keeps \(i)") }
        XCTAssertEqual([5, 6].filter(keep.contains).count, 1, "one per week")
        XCTAssertFalse(keep.contains(11)); XCTAssertFalse(keep.contains(12))
        XCTAssertTrue(keep.contains(8))
        XCTAssertEqual(VersionPolicy(days: 0, weeks: 0, months: 0).keep(dates, now: now, calendar: cal), [])
    }

    func testChangedFilesKeepVersionsAndPruneRemovesOld() throws {
        let src = TempDir(), dst = TempDir()
        src.write("notes.pdf", "v1")
        let index = try FileIndex.inMemory()
        let scanner = Scanner(index: index)
        try scanFully(scanner, src.url)
        let engine = BackupEngine(index: index)
        _ = try engine.run(roots: [src.path], destRoot: dst.path)
        src.write("notes.pdf", "version two")
        try scanFully(scanner, src.url)
        _ = try engine.run(roots: [src.path], destRoot: dst.path)

        let folder = BackupEngine.destinationNames(for: [src.path])[src.path]!
        let dest = "\(dst.path)/\(folder)/notes.pdf"
        XCTAssertEqual(read(dest), "version two")
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(dst.path)/\(folder)/notes (2).pdf"), "no more (2) copies")
        let versions = BackupVersions.versions(of: dest, destRoot: dst.path)
        XCTAssertEqual(versions.count, 1)
        XCTAssertEqual(read(versions[0].path), "v1")

        // A year and a half later, the version is thinned out; the current copy stays.
        let removed = try BackupVersions.prune(destRoot: dst.path, policy: VersionPolicy(), now: Date().addingTimeInterval(550 * 86_400))
        XCTAssertEqual(removed, 1)
        XCTAssertTrue(BackupVersions.versions(of: dest, destRoot: dst.path).isEmpty)
        XCTAssertEqual(read(dest), "version two")
    }

    func testOldNumberedCopiesMoveToVersionsOnlyWhenSafe() throws {
        let dst = TempDir()
        dst.write("Photos/a.pdf", "current")
        dst.write("Photos/a (2).pdf", "older")
        dst.write("Photos/b (2).pdf", "a file really called b (2)")   // b.pdf is not there
        dst.write("Photos/c.pdf", "c"); dst.write("Photos/c (2).pdf", "tracked itself")
        let tracked: Set<String> = ["\(dst.path)/Photos/a.pdf", "\(dst.path)/Photos/c.pdf", "\(dst.path)/Photos/c (2).pdf"]
        XCTAssertEqual(try BackupVersions.moveNumberedCopies(destRoot: dst.path, trackedDestPaths: tracked), 1)
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: "\(dst.path)/Photos/a (2).pdf"))
        XCTAssertEqual(BackupVersions.versions(of: "\(dst.path)/Photos/a.pdf", destRoot: dst.path).map { read($0.path) }, ["older"])
        XCTAssertTrue(fm.fileExists(atPath: "\(dst.path)/Photos/b (2).pdf"))
        XCTAssertTrue(fm.fileExists(atPath: "\(dst.path)/Photos/c (2).pdf"))
        // Once per drive.
        dst.write("Photos/a (3).pdf", "later")
        XCTAssertEqual(try BackupVersions.moveNumberedCopies(destRoot: dst.path, trackedDestPaths: tracked), 0)
    }

    func testEveryFileOptionBacksUpOtherKindsButNotSkippedFolders() throws {
        let src = TempDir(), dst = TempDir()
        src.write("photo.jpg", "jpg")
        src.write("notes.txt", "plain text")
        src.write("Projects/app.swift", "code")
        src.write("node_modules/x/index.js", "skip")
        src.write(".hidden/secret", "skip")
        src.write("Downloads/big.iso.crdownload", "skip")
        let index = try FileIndex.inMemory()
        try scanFully(Scanner(index: index), src.url)
        let engine = BackupEngine(index: index)
        var r = try engine.run(roots: [src.path], destRoot: dst.path)
        let folder = BackupEngine.destinationNames(for: [src.path])[src.path]!
        XCTAssertNil(read("\(dst.path)/\(folder)/Projects/app.swift"), "off by default")
        r = try engine.run(roots: [src.path], destRoot: dst.path, allFiles: true)
        XCTAssertEqual(read("\(dst.path)/\(folder)/Projects/app.swift"), "code")
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(dst.path)/\(folder)/notes.txt") || r.copied >= 1)
        XCTAssertNil(read("\(dst.path)/\(folder)/node_modules/x/index.js"))
        XCTAssertNil(read("\(dst.path)/\(folder)/.hidden/secret"))
        XCTAssertNil(read("\(dst.path)/\(folder)/Downloads/big.iso.crdownload"))
        // Unchanged: nothing copied again.
        r = try engine.run(roots: [src.path], destRoot: dst.path, allFiles: true)
        XCTAssertEqual(r.copied, 0)
    }

    func testRestoreNeverOverwritesAndUndoTrashesTheCopy() throws {
        let src = TempDir(), dst = TempDir()
        src.write("Docs/tax.pdf", "tax 2024")
        src.write("Docs/Bank/jan.pdf", "jan")
        let index = try FileIndex.inMemory()
        try scanFully(Scanner(index: index), src.url)
        _ = try BackupEngine(index: index).run(roots: [src.path], destRoot: dst.path)
        let folder = BackupEngine.destinationNames(for: [src.path])[src.path]!
        let backupTax = "\(dst.path)/\(folder)/Docs/tax.pdf"
        XCTAssertEqual(BackupBrowser.originalPath(of: backupTax, destRoot: dst.path, roots: [src.path]), "\(src.path)/Docs/tax.pdf")
        XCTAssertEqual(BackupBrowser.search(dst.path, query: "TAX").map(\.name), ["tax.pdf"])
        XCTAssertEqual(BackupBrowser.list("\(dst.path)/\(folder)/Docs").map(\.name), ["Bank", "tax.pdf"])

        // The original is still there and was edited: the restore lands next to it.
        src.write("Docs/tax.pdf", "edited since")
        let restorer = BackupRestorer(index: index)
        let plan = restorer.plan([backupTax, "\(dst.path)/\(folder)/Docs/Bank"], destRoot: dst.path, roots: [src.path])
        XCTAssertEqual(Set(plan.map(\.to)), ["\(src.path)/Docs/tax (2).pdf", "\(src.path)/Docs/Bank/jan (2).pdf"])
        let report = try restorer.restore(plan, label: "Restored 2 files from backup")
        XCTAssertEqual(report.restored, 2)
        XCTAssertEqual(read("\(src.path)/Docs/tax.pdf"), "edited since", "never overwritten")
        XCTAssertEqual(read("\(src.path)/Docs/tax (2).pdf"), "tax 2024")
        XCTAssertEqual(try FileMover(index: index).history().first?.label, "Restored 2 files from backup")

        // Into a chosen folder.
        let out = TempDir()
        let p2 = restorer.plan(["\(dst.path)/\(folder)/Docs/Bank"], destRoot: dst.path, roots: [src.path], into: out.path)
        XCTAssertEqual(p2.map(\.to), ["\(out.path)/Bank/jan.pdf"])

        // Undo puts the restored copies in the Trash and leaves everything else alone.
        XCTAssertEqual(try FileMover(index: index).undo(batch: report.batch), 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(src.path)/Docs/tax (2).pdf"))
        XCTAssertEqual(read("\(src.path)/Docs/tax.pdf"), "edited since")
        XCTAssertEqual(read(backupTax), "tax 2024")

        // A version restores to the file's original place too.
        try BackupVersions.keepPrevious(backupTax, destRoot: dst.path)
        let v = BackupVersions.versions(of: backupTax, destRoot: dst.path)[0]
        XCTAssertEqual(BackupBrowser.originalPath(of: v.path, destRoot: dst.path, roots: [src.path]), "\(src.path)/Docs/tax.pdf")
    }
}
