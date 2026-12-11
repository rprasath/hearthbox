import XCTest
@testable import OrganizerCore

final class ScanSmarterTests: XCTestCase {
    func makeDotNetTree(_ t: TempDir) {
        t.write("Documents/Taxes/2025.pdf", "%PDF tax")
        t.write("Documents/Billing/README.md", "# Billing app")
        t.write("Documents/Billing/Billing.csproj", "<Project/>")
        t.write("Documents/Billing/notes.txt", "todo")
        t.write("Documents/Billing/bin/Debug/app.txt", "x")
        t.write("Documents/Billing/obj/project.assets.txt", "x")
        t.write("Documents/site/package.json", "{}")
        t.write("Documents/site/docs/guide.md", "guide")
        t.write("Pictures/Old.photoslibrary/originals/a.txt", "x")
        t.write("Documents/Win.pvm/config.txt", "x")
    }

    func testCodeProjectsAppLibrariesAndVMsAreKeptWhole() throws {
        let t = TempDir(); makeDotNetTree(t)
        let index = try FileIndex.inMemory()
        let r = try Scanner(index: index).scan(root: t.url)
        let paths = try index.files(kind: .document).map { String($0.path.dropFirst(t.path.count + 1)) }
        XCTAssertEqual(paths, ["Documents/Taxes/2025.pdf"])
        XCTAssertEqual(r.added, 1)
        let units = try ScanUnits.all(index: index)
        let byName = Dictionary(uniqueKeysWithValues: units.map { ($0.name, $0) })
        XCTAssertEqual(byName["Billing"]?.label, ".NET")
        XCTAssertEqual(byName["Billing"]?.kind, .code)
        XCTAssertEqual(byName["site"]?.label, "JavaScript")
        XCTAssertEqual(byName["Old.photoslibrary"]?.kind, .appLibrary)
        XCTAssertEqual(byName["Win.pvm"]?.kind, .virtualMachine)
        XCTAssertGreaterThan(byName["Billing"]?.size ?? 0, 0)
    }

    func testExplicitTickWinsOverDetection() throws {
        let t = TempDir(); makeDotNetTree(t)
        let index = try FileIndex.inMemory()
        var s = Scanner(index: index)
        s.explicitPaths = [t.path + "/Documents/Billing"]
        _ = try s.scan(root: t.url)
        let names = Set(try index.files(kind: .document).map { ($0.path as NSString).lastPathComponent })
        XCTAssertTrue(names.isSuperset(of: ["README.md", "notes.txt", "2025.pdf"]))
    }

    func testUpgradeLeavesOutFilesInsideProjectsFromIndexOnly() throws {
        let t = TempDir(); makeDotNetTree(t)
        let index = try FileIndex.inMemory()
        // What an older version indexed: everything.
        var old = Scanner(index: index)
        old.explicitPaths = [t.path + "/Documents/Billing", t.path + "/Documents/site"]
        _ = try old.scan(root: t.url)
        XCTAssertGreaterThan(try index.files(kind: .document).count, 1)
        let r = try ScanUnits.cleanUpIndex(index, explicit: [])
        XCTAssertGreaterThanOrEqual(r.files, 5)
        XCTAssertEqual(Set(r.units.map(\.name)), ["Billing", "site"])
        XCTAssertEqual(try index.files(kind: .document).map { ($0.path as NSString).lastPathComponent }, ["2025.pdf"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.path + "/Documents/Billing/README.md"), "files are not touched")
    }

    func testClassifyPrefersSpecificMarkerOverGit() {
        XCTAssertEqual(ScanUnits.classify(name: "App", contents: [".git", "App.sln"])?.1, ".NET")
        XCTAssertEqual(ScanUnits.classify(name: "App", contents: [".git", "README.md"])?.1, "Git")
        XCTAssertEqual(ScanUnits.classify(name: "Lib", contents: ["Cargo.toml"])?.1, "Rust")
        XCTAssertNil(ScanUnits.classify(name: "Taxes", contents: ["2025.pdf"]))
        XCTAssertEqual(ScanUnits.classify(name: "Cat.lrdata", contents: [])?.0, .appLibrary)
    }

    func testBackupOfCodeProjectsSkipsBuildOutput() throws {
        let t = TempDir(); makeDotNetTree(t)
        let files = BackupEngine.otherFiles(roots: [t.path], indexed: [], excludedPaths: [], codeProjects: true)
            .filter(\.inProject).map { String($0.path.dropFirst(t.path.count + 1)) }
        XCTAssertTrue(files.contains("Documents/Billing/Billing.csproj"))
        XCTAssertTrue(files.contains("Documents/Billing/README.md"))
        XCTAssertFalse(files.contains { $0.contains("/bin/") || $0.contains("/obj/") })
        XCTAssertFalse(files.contains { $0.contains("photoslibrary") || $0.contains(".pvm") })
        let none = BackupEngine.otherFiles(roots: [t.path], indexed: [], excludedPaths: [], codeProjects: false)
        XCTAssertFalse(none.contains { $0.path.contains("/Billing/") })
    }

    // MARK: Folder rules

    func testRulesNestAndTickBeatsAutoExclusion() {
        var r = ScanRules()
        r.set("/Users/a/Documents", on: true)
        XCTAssertEqual(r.state("/Users/a/Documents"), .on)
        XCTAssertTrue(r.isIncluded("/Users/a/Documents/New/Later"), "new subfolders of a ticked folder are included")
        r.set("/Users/a/Documents/Old", on: false)
        XCTAssertEqual(r.state("/Users/a/Documents"), .mixed)
        XCTAssertFalse(r.isIncluded("/Users/a/Documents/Old/x"))
        r.set("/Users/a/Documents/Old/Keep", on: true)
        XCTAssertTrue(r.isIncluded("/Users/a/Documents/Old/Keep/y"))
        XCTAssertEqual(r.state("/Users/a/Documents/Old"), .mixed)
        // Ticking the parent again covers everything and clears the rules under it.
        r.set("/Users/a/Documents", on: true)
        XCTAssertEqual(r, ScanRules(includes: ["/Users/a/Documents"]))
        XCTAssertEqual(r.state("/Users"), .mixed)
        // A code project inside is left out until ticked itself.
        XCTAssertFalse(r.isIncluded("/Users/a/Documents/App", autoExcluded: true))
        r.set("/Users/a/Documents/App", on: true, autoExcluded: true)
        XCTAssertTrue(r.isIncluded("/Users/a/Documents/App", autoExcluded: true))
        r.set("/Users/a/Documents", on: false)
        XCTAssertEqual(r, ScanRules())
    }

    func testTickedHomeDoesNotReachICloudDrive() {
        let icloud = "/Users/a/Library/Mobile Documents/com~apple~CloudDocs"
        var r = ScanRules(includes: ["/Users/a"], boundaries: [icloud, "/Users/a/Library"])
        XCTAssertTrue(r.isIncluded("/Users/a/Pictures"))
        XCTAssertFalse(r.isIncluded(icloud + "/Taxes"))
        r.set(icloud, on: true)
        XCTAssertTrue(r.isIncluded(icloud + "/Taxes"))
        r.set(icloud + "/Old", on: false)
        XCTAssertFalse(r.isIncluded(icloud + "/Old/x"))
    }

    func testExistingFoldersBecomeRulesWithoutChange() throws {
        var c = LibraryConfig()
        c.folders = [SourceFolder(path: "/Users/a/Pictures", role: .photos), SourceFolder(path: "/Volumes/Backup", role: .backup)]
        XCTAssertEqual(c.scanRules.includes, ["/Users/a/Pictures"])
        XCTAssertEqual(c.scanRules.excludes, [])
        var r = c.scanRules
        r.set("/Users/a/Pictures/Screenshots", on: false)
        r.set("/Users/a/Documents", on: true)
        c.scanRules = r
        XCTAssertEqual(c.folders.first { $0.path == "/Users/a/Pictures" }?.role, .photos, "existing role kept")
        XCTAssertEqual(c.folders.first { $0.path == "/Users/a/Documents" }?.role, .everything)
        XCTAssertNotNil(c.backupFolder)
        XCTAssertTrue(c.excludedPaths(whenScanning: "/Users/a/Pictures").contains("/Users/a/Pictures/Screenshots"))
        let back = try JSONDecoder().decode(LibraryConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.scanExcludedFolders, ["/Users/a/Pictures/Screenshots"])
    }
}
