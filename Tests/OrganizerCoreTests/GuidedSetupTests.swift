import XCTest
@testable import OrganizerCore

/// Plan v2, 1.3.0: the stage gate, duplicates by folder pair with the keeper rule, per-folder progress.
final class GuidedSetupTests: XCTestCase {
    func f(_ path: String, sha: String, size: Int64 = 1000, kind: FileKind = .photo, cloud: Bool = false,
           days: Double = 0, px: Int? = nil) -> IndexedFile {
        IndexedFile(path: path, root: "/", size: size, modified: Date(timeIntervalSince1970: 1_600_000_000 + days * 86400),
                    sha256: sha, kind: kind, pixelWidth: px, pixelHeight: px, inCloud: cloud)
    }
    let mac: (String) -> String = { p in p.hasPrefix("/Volumes/Old/") ? "old" : (p.hasPrefix("/Volumes/SSD/") ? "ssd" : "mac") }

    func testOnlyFingerprintsRunDuringSetup() {
        var c = LibraryConfig()
        XCTAssertTrue(c.backgroundScheduler.setupStage)
        let s = c.backgroundScheduler
        XCTAssertTrue(s.isEnabled(.fingerprintMedia))
        XCTAssertTrue(s.isEnabled(.fingerprintDocuments))
        XCTAssertFalse(s.isEnabled(.thumbnails))
        XCTAssertFalse(s.isEnabled(.faces))
        XCTAssertFalse(s.isEnabled(.aiReading))
        XCTAssertFalse(s.isEnabled(.documentText))
        c.guideStep = 7
        XCTAssertTrue(c.backgroundScheduler.isEnabled(.thumbnails), "step 7 makes things searchable")
        c.guideStep = 4; c.guideFinished = true
        XCTAssertTrue(c.backgroundScheduler.isEnabled(.faces))
        // Old settings files have no guide: the guide starts at step 1.
        let old = try! JSONDecoder().decode(LibraryConfig.self, from: Data(#"{"setupComplete":true}"#.utf8))
        XCTAssertEqual(old.guideStep, 1)
        XCTAssertFalse(old.guideFinished)
        let round = try! JSONDecoder().decode(LibraryConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(round.guideStep, 4)
        XCTAssertTrue(round.guideFinished)
    }

    func testKeeperRule() {
        let lib = ["/Users/p/Library/Photos"]
        let k = { (g: [IndexedFile]) in FolderPairs.keeper(g, libraryRoots: lib, isPreferredDrive: { !$0.hasPrefix("/Volumes/Old/") })?.path }
        // 1. Already in the library wins.
        XCTAssertEqual(k([f("/Volumes/Old/Goa trip/a.jpg", sha: "x"), f("/Users/p/Library/Photos/2019/a.jpg", sha: "x")]), "/Users/p/Library/Photos/2019/a.jpg")
        // 2. A named folder over DCIM, Untitled or a date folder.
        XCTAssertEqual(k([f("/Volumes/Old/DCIM/100APPLE/a.jpg", sha: "x"), f("/Volumes/Old/Goa trip/a.jpg", sha: "x")]), "/Volumes/Old/Goa trip/a.jpg")
        XCTAssertEqual(k([f("/Users/p/Pictures/2019-03-02/a.jpg", sha: "x"), f("/Volumes/Old/Goa trip/a.jpg", sha: "x")]), "/Volumes/Old/Goa trip/a.jpg")
        // 3. The original over a copy or edit.
        XCTAssertEqual(k([f("/Users/p/Trip/a copy.jpg", sha: "x"), f("/Users/p/Trip/a.jpg", sha: "x")]), "/Users/p/Trip/a.jpg")
        XCTAssertEqual(k([f("/Users/p/Trip/a (1).jpg", sha: "x"), f("/Users/p/Trip/a.jpg", sha: "x")]), "/Users/p/Trip/a.jpg")
        // 4. This Mac over an old drive.
        XCTAssertEqual(k([f("/Volumes/Old/Trip/a.jpg", sha: "x"), f("/Users/p/Trip/a.jpg", sha: "x")]), "/Users/p/Trip/a.jpg")
        // 5. Then the oldest.
        XCTAssertEqual(k([f("/Users/p/Trip/a.jpg", sha: "x", days: 5), f("/Users/p/Trip2/a.jpg", sha: "x", days: 1)]), "/Users/p/Trip2/a.jpg")
        // Never an iCloud-only file.
        XCTAssertEqual(k([f("/Users/p/Trip/a.jpg", sha: "", cloud: true), f("/Users/p/Trip2/a.jpg", sha: "x", days: 9)]), "/Users/p/Trip2/a.jpg")
    }

    func testPairsGroupByFolderAndChooseFate() {
        var files: [IndexedFile] = []
        for i in 0..<5 {
            files.append(f("/Users/p/Pictures/Goa trip/p\(i).jpg", sha: "s\(i)"))
            files.append(f("/Volumes/Old/Backup/Goa/p\(i).jpg", sha: "s\(i)"))            // another drive: a backup copy
        }
        for i in 0..<3 {
            files.append(f("/Users/p/Pictures/Goa trip/p\(i) copy.jpg", sha: "s\(i)"))     // same drive: parked
        }
        files.append(f("/Users/p/Desktop/only.jpg", sha: "u"))                               // no copies
        files.append(f("/Users/p/Library/Mobile Documents/com~apple~CloudDocs/p0.jpg", sha: "", size: 1000, cloud: true))
        files.append(f("/Users/p/Pictures/Hearthbox Review/Duplicates/old.jpg", sha: "s1"))  // already parked: ignored
        let pairs = FolderPairs.pairs(files, libraryRoots: [], physical: mac, isPreferredDrive: { !$0.hasPrefix("/Volumes/") })
        XCTAssertEqual(pairs.count, 3)
        let toOld = pairs.first { $0.extraFolder == "/Volumes/Old/Backup/Goa" }
        XCTAssertEqual(toOld?.keepFolder, "/Users/p/Pictures/Goa trip")
        XCTAssertEqual(toOld?.extras.count, 5)
        XCTAssertEqual(toOld?.backupCount, 5, "copies on the old drive are counted as backups, not moved")
        let same = pairs.first { $0.extraFolder == "/Users/p/Pictures/Goa trip" && $0.keepFolder == "/Users/p/Pictures/Goa trip" }
        XCTAssertEqual(same?.parkCount, 3)
        let cloud = pairs.first { $0.extraFolder.contains("CloudDocs") }
        XCTAssertEqual(cloud?.extras.first?.match, .cloudName)
        XCTAssertEqual(cloud?.extras.first?.fate, .park)
        XCTAssertEqual(pairs.first?.extras.count, 5, "biggest pair first")

        // Parking: Review on the extra's own drive, so nothing is copied across drives.
        let moves = FolderPairs.parkMoves(pairs, mainReview: "/Users/p/Hearthbox Review")
        XCTAssertEqual(moves.count, 4)
        XCTAssertTrue(moves.allSatisfy { $0.to.hasPrefix("/Users/p/Hearthbox Review/Duplicates/") })
        XCTAssertEqual(FolderPairs.parkRoot(for: "/Volumes/Old/x/a.jpg", mainReview: "/Users/p/Hearthbox Review"), "/Volumes/Old/Hearthbox Review")
        XCTAssertEqual(FolderPairs.parkRoot(for: "/Volumes/SSD/x/a.jpg", mainReview: "/Volumes/SSD/Lib/Hearthbox Review"), "/Volumes/SSD/Lib/Hearthbox Review")
    }

    func testLookAlikesPairWithTheBetterCopyKept() {
        let big = f("/Users/p/Pictures/Trip/a.jpg", sha: "big", size: 4_000_000, px: 4000)
        var small = f("/Users/p/Downloads/a-WA0001.jpg", sha: "small", size: 200_000, px: 800)
        var bigP = big
        bigP.perceptualHash = 0x0F0F_0F0F_0F0F_0F0F
        small.perceptualHash = 0x0F0F_0F0F_0F0F_0F0E
        let pairs = FolderPairs.pairs([bigP, small], libraryRoots: [], physical: mac, isPreferredDrive: { _ in true })
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs[0].extras.first?.file.path, small.path)
        XCTAssertEqual(pairs[0].extras.first?.match, .lookAlike)
    }

    func testFolderProgressCountsPerFolder() throws {
        let index = try FileIndex.inMemory()
        try index.upsert(IndexedFile(path: "/a/1.jpg", root: "/a", size: 10, modified: Date(), sha256: "x", kind: .photo))
        try index.upsert(IndexedFile(path: "/a/2.jpg", root: "/a", size: 20, modified: Date(), sha256: "", kind: .photo))
        try index.upsert(IndexedFile(path: "/a/3.pdf", root: "/a", size: 5, modified: Date(), sha256: "", kind: .document, inCloud: true))
        try index.upsert(IndexedFile(path: "/b/1.mov", root: "/b", size: 100, modified: Date(), sha256: "y", kind: .video))
        let p = try FolderProgress.all(index)
        XCTAssertEqual(p["/a"]?.files, 3)
        XCTAssertEqual(p["/a"]?.photos, 2)
        XCTAssertEqual(p["/a"]?.documents, 1)
        XCTAssertEqual(p["/a"]?.bytes, 35)
        XCTAssertEqual(p["/a"]?.toFingerprint, 1, "the iCloud-only file is not waiting for a fingerprint")
        XCTAssertEqual(p["/b"]?.fingerprintDone, true)
    }
}
