import CryptoKit
import XCTest
@testable import OrganizerCore

/// Two simulated Macs: their own clocks and "published" memory, one shared temp folder as iCloud Drive.
final class SharedStateTests: XCTestCase {
    final class Mac {
        let id: String
        let folder: SharedFolder
        let clock: HybridClock
        var key: SymmetricKey
        var epoch: Int
        var published: [String: String] = [:]
        var local: [String: String] = [:]
        init(_ id: String, root: URL, passphrase: String, wall: @escaping () -> Int64) throws {
            self.id = id
            folder = SharedFolder(root: root, mac: id)
            clock = HybridClock(mac: id, wall: wall)
            let (e, salt) = try folder.salt()!
            epoch = e
            key = FamilyKey.derive(passphrase: passphrase, salt: salt, epoch: e, iterations: 1000)
            try folder.verify(key, epoch: e)
        }
        /// One sync round: publish local changes, take over the others' newer values.
        func sync() throws {
            let merged = SharedMerge.latest(folder.readAll(key: key, epoch: epoch).entries)
            let r = SharedMerge.sync(local: local, published: &published, merged: merged, me: id, clock: clock)
            try folder.append(r.publish, key: key, epoch: epoch)
            for (k, v) in r.apply { local[k] = v ?? nil }
        }
        var merged: [String: SharedEntry] { SharedMerge.latest(folder.readAll(key: key, epoch: epoch).entries) }
    }

    var time: Int64 = 1_000
    func makePair() throws -> (Mac, Mac, URL) {
        let root = URL(fileURLWithPath: TempDir().path).appendingPathComponent("iCloud/Hearthbox")
        let mini = try Mac("mini", root: root, passphrase: "family words", wall: { [unowned self] in self.time })
        let book = try Mac("book", root: root, passphrase: "family words", wall: { [unowned self] in self.time })
        return (mini, book, root)
    }

    func testMergeRulesAndProfilesBothWays() throws {
        let (mini, book, _) = try makePair()
        mini.local["rules"] = #"["pdf to Documents"]"#
        mini.local["profile:asha"] = #"{"name":"Asha"}"#
        try mini.sync()
        time += 10
        try book.sync()
        XCTAssertEqual(book.local["rules"], #"["pdf to Documents"]"#)
        XCTAssertEqual(book.local["profile:asha"], #"{"name":"Asha"}"#)
        book.local["profile:ravi"] = #"{"name":"Ravi"}"#
        time += 10
        try book.sync()
        try mini.sync()
        XCTAssertEqual(mini.local["profile:ravi"], #"{"name":"Ravi"}"#)
        // Nothing left to publish when nothing changed.
        let before = mini.folder.readAll(key: mini.key, epoch: mini.epoch).entries.count
        try mini.sync(); try book.sync()
        XCTAssertEqual(mini.folder.readAll(key: mini.key, epoch: mini.epoch).entries.count, before)
    }

    func testConflictNewestWinsOnBothMacs() throws {
        let (mini, book, _) = try makePair()
        mini.local["topics"] = #"["Taxes"]"#
        try mini.sync(); try book.sync()
        // Both change it offline; the Mac book writes later.
        time += 10
        mini.local["topics"] = #"["Taxes","Health"]"#
        try mini.sync()
        time += 10
        book.local["topics"] = #"["Taxes","School"]"#
        try book.sync()
        time += 10
        try mini.sync(); try book.sync(); try mini.sync()
        XCTAssertEqual(mini.local["topics"], #"["Taxes","School"]"#)
        XCTAssertEqual(book.local["topics"], #"["Taxes","School"]"#)
        // Same clock time: decided by the Mac id, the same way on both.
        mini.local["x"] = "1"; book.local["x"] = "2"
        try mini.sync(); try book.sync(); try mini.sync(); try book.sync()
        XCTAssertEqual(mini.local["x"], book.local["x"])
        // Read order does not matter.
        let entries = mini.folder.readAll(key: mini.key, epoch: mini.epoch).entries
        XCTAssertEqual(SharedMerge.latest(entries), SharedMerge.latest(entries.reversed()))
    }

    func testWrongPassphraseIsRefusedAndReadsNothing() throws {
        let (mini, _, root) = try makePair()
        mini.local["rules"] = "[]"
        try mini.sync()
        let folder = SharedFolder(root: root, mac: "intruder")
        let (e, salt) = try folder.salt()!
        let wrong = FamilyKey.derive(passphrase: "guess", salt: salt, epoch: e, iterations: 1000)
        XCTAssertThrowsError(try folder.verify(wrong, epoch: e)) { XCTAssertEqual($0 as? SharedStateError, .wrongPassphrase) }
        let r = folder.readAll(key: wrong, epoch: e)
        XCTAssertTrue(r.entries.isEmpty)
        XCTAssertGreaterThan(r.unreadable, 0)
        // Logs hold no readable text.
        let raw = try String(contentsOf: root.appendingPathComponent("mini/log-\(e)"), encoding: .utf8)
        XCTAssertFalse(raw.contains("rules"))
    }

    func testEntriesClaimingAnotherMacAreIgnored() throws {
        let (mini, book, root) = try makePair()
        // The Mac book's folder holds an entry signed as the mini: dropped.
        let fake = SharedFolder(root: root, mac: "book")
        try fake.append([SharedEntry(key: "rules", value: "\"evil\"", at: HLC(wall: 99_999, counter: 0, mac: "mini"))], key: book.key, epoch: book.epoch)
        XCTAssertNil(mini.merged["rules"])
    }

    func testRotateKeyReencryptsOwnLog() throws {
        let (mini, book, _) = try makePair()
        mini.local["rules"] = "[1]"
        try mini.sync()
        let (newKey, newEpoch) = try mini.folder.rotate(oldKey: mini.key, oldEpoch: mini.epoch, passphrase: "new words")
        XCTAssertEqual(newEpoch, 2)
        XCTAssertEqual(book.folder.latestEpoch, 2)
        // The Mac book needs the new passphrase: the old one fails for epoch 2.
        let (_, salt2) = try book.folder.salt(epoch: 2, create: false)!
        XCTAssertThrowsError(try book.folder.verify(FamilyKey.derive(passphrase: "family words", salt: salt2, epoch: 2), epoch: 2))
        let ok = FamilyKey.derive(passphrase: "new words", salt: salt2, epoch: 2)
        XCTAssertNoThrow(try book.folder.verify(ok, epoch: 2))
        XCTAssertEqual(SharedMerge.latest(book.folder.readAll(key: ok, epoch: 2).entries)["rules"]?.value, "[1]")
        _ = newKey
    }

    func testOwnersRequestsAndTakeOver() throws {
        let (mini, book, _) = try makePair()
        let home = "/Users/p"
        for (k, v) in FolderOwners.defaults(me: "mini", role: .home, library: "/Volumes/SSD/Library", drives: ["/Volumes/Pool1"], home: home, ownFolders: []) {
            mini.local[FolderOwners.prefix + k] = SharedJSON.string(v)
        }
        for (k, v) in FolderOwners.defaults(me: "book", role: .companion, library: "/Volumes/SSD/Library", drives: [], home: home,
                                            ownFolders: ["/Users/p/Pictures"]) {
            book.local[FolderOwners.prefix + k] = SharedJSON.string(v)
        }
        try mini.sync(); try book.sync(); try mini.sync()
        let owners = FolderOwners.owners(book.merged)
        XCTAssertEqual(FolderOwners.owner(of: "/Volumes/SSD/Library/Photos/2024/a.jpg", owners: owners), "mini")
        XCTAssertEqual(FolderOwners.owner(of: "/Users/p/Pictures/x.jpg", owners: owners), "book")
        XCTAssertEqual(FolderOwners.owner(of: "/Users/p/Library/Mobile Documents/x.pdf", owners: owners), "mini")
        XCTAssertFalse(FolderOwners.canChange("/Volumes/SSD/Library/a.jpg", me: "book", owners: owners))
        XCTAssertTrue(FolderOwners.canChange("/tmp/elsewhere", me: "book", owners: owners))

        // The Mac book approves a move inside the library: it becomes a request to the mini.
        let moves = [PlannedMove(from: "/Volumes/SSD/Library/Photos/a.jpg", to: "/Volumes/SSD/Library/Hearthbox Review/a.jpg"),
                     PlannedMove(from: "/Users/p/Pictures/b.jpg", to: "/Users/p/Pictures/2024/b.jpg")]
        let split = ChangeRequests.split(moves, me: "book", myName: "MacBook", owners: owners, label: "Parked 1 duplicate")
        XCTAssertEqual(split.mine.map(\.from), ["/Users/p/Pictures/b.jpg"])
        XCTAssertEqual(split.requests.count, 1)
        XCTAssertEqual(split.requests[0].owner, "mini")
        book.local[ChangeRequests.prefix + split.requests[0].id] = SharedJSON.string(split.requests[0])
        try book.sync(); try mini.sync()
        let waiting = ChangeRequests.waiting(for: "mini", mini.merged)
        XCTAssertEqual(waiting.map(\.label), ["Parked 1 duplicate"])
        XCTAssertTrue(ChangeRequests.waiting(for: "book", book.merged).isEmpty)
        // The mini carries it out and reports; both see "done".
        mini.local[ChangeRequests.statusPrefix + waiting[0].id] = SharedJSON.string(ChangeRequest.Status.done)
        try mini.sync(); try book.sync()
        XCTAssertEqual(ChangeRequests.all(book.merged).first?.1, .done)
        XCTAssertTrue(ChangeRequests.waiting(for: "mini", mini.merged).isEmpty)

        // The MacBook is retired: the mini takes over its folders.
        for (k, v) in FolderOwners.takeOver("book", me: "mini", owners: FolderOwners.owners(mini.merged)) { mini.local[k] = v }
        time += 10
        try mini.sync()
        XCTAssertEqual(FolderOwners.owner(of: "/Users/p/Pictures/x.jpg", owners: FolderOwners.owners(mini.merged)), "mini")
    }

    func testCompanionTodayLine() {
        let now = Date(timeIntervalSince1970: 100_000)
        var macs = ["mini": MacStatus(name: "Mac mini", role: .home, protectionCheckedAt: now.addingTimeInterval(-3 * 3600), filesShort: 0, seen: now)]
        XCTAssertEqual(MacStatus.homeLine(macs, me: "book", notSentHome: 0, now: now), "Last checked on Mac mini 3 hours ago: all files have two copies.")
        XCTAssertEqual(MacStatus.homeLine(macs, me: "book", notSentHome: 4, now: now), "4 files are on this Mac only, not sent home to Mac mini yet.")
        macs["mini"]?.filesShort = 12
        XCTAssertEqual(MacStatus.homeLine(macs, me: "book", notSentHome: 0, now: now), "Last checked on Mac mini 3 hours ago: 12 files have one copy.")
        XCTAssertNil(MacStatus.homeLine(macs, me: "mini", notSentHome: 0, now: now))
    }
}

final class HomeMacTodayTests: XCTestCase {
    func testCompanionCardComesFirst() {
        var i = TodayInputs()
        i.homeMacLine = "Last checked on Mac mini 2 hours ago: all files have two copies."
        i.reviewCount = 3
        XCTAssertEqual(TodayCards.cards(i).first?.kind, .homeMac)
    }

    func testPoolDriveRemembersItsMac() throws {
        let t = TempDir()
        let probe = FakeVolumeProbe([VolumeFacts(volumeUUID: "v1", name: "Pool", mountPath: t.path + "/Pool", physicalID: "p1",
                                                 capacity: 1_000_000, free: 1_000_000, isInternal: false)])
        try FileManager.default.createDirectory(atPath: t.path + "/Pool", withIntermediateDirectories: true)
        _ = try PoolStore.add(mountPath: t.path + "/Pool", libraryName: "Mac mini", index: try FileIndex.inMemory(), probe: probe)
        XCTAssertEqual(PoolStore.ownerMac(mountPath: t.path + "/Pool"), MacID.current())
        XCTAssertNil(PoolStore.ownerMac(mountPath: t.path + "/Other"))
    }
}
