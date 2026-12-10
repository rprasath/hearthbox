import XCTest
@testable import OrganizerCore

final class UpdateCheckTests: XCTestCase {
    func testVersionCompare() {
        func v(_ s: String) -> AppVersion { AppVersion(s)! }
        XCTAssertLessThan(v("0.2.0"), v("0.10.0"))
        XCTAssertLessThan(v("v0.2.0"), v("0.2.1"))
        XCTAssertEqual(v("1.0"), v("1.0.0"))
        XCTAssertLessThan(v("1.0.0-beta.2"), v("1.0.0"))
        XCTAssertLessThan(v("1.0.0-beta.2"), v("1.0.0-beta.10"))
        XCTAssertFalse(v("1.0.0") < v("1.0.0"))
        XCTAssertNil(AppVersion("latest"))
        XCTAssertNil(AppVersion("1..2"))
        XCTAssertEqual(v("v2.3.4").description, "2.3.4")
    }

    func testParseGitHubAnswer() throws {
        let json = #"{"tag_name":"v0.3.0","name":"Hearthbox 0.3.0","html_url":"https://github.com/rprasath/hearthbox/releases/tag/v0.3.0","draft":false,"prerelease":false,"assets":[]}"#
        let r = try XCTUnwrap(UpdateCheck.parse(Data(json.utf8)))
        XCTAssertEqual(r.version, AppVersion("0.3.0"))
        XCTAssertEqual(r.pageURL.absoluteString, "https://github.com/rprasath/hearthbox/releases/tag/v0.3.0")
        XCTAssertEqual(UpdateCheck.newer(r, than: "0.2.0")?.tag, "v0.3.0")
        XCTAssertNil(UpdateCheck.newer(r, than: "0.3.0"))
        XCTAssertNil(UpdateCheck.newer(r, than: "1.0.0"))

        // A private repo or a missing release answers 404 with this body; it must be ignored quietly.
        XCTAssertNil(UpdateCheck.parse(Data(#"{"message":"Not Found","documentation_url":"https://docs.github.com"}"#.utf8)))
        XCTAssertNil(UpdateCheck.parse(Data("<html>".utf8)))
        XCTAssertNil(UpdateCheck.parse(Data(#"{"tag_name":"v9.0.0","html_url":"https://x","prerelease":true}"#.utf8)))
        XCTAssertEqual(UpdateCheck.parse(Data(#"{"tag_name":"v9.0.0","html_url":"https://x","name":""}"#.utf8))?.name, "Hearthbox 9.0.0")
    }

    func testOnceADay() {
        let now = Date()
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-25 * 3600), now: now))
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(3600), now: now), "a clock set back does not stop checks")
    }
}

final class FolderAccessTests: XCTestCase {
    func testWhichPromptsToExpect() {
        let home = "/Users/me"
        XCTAssertEqual(FolderAccess.promptedLocations(for: ["/Users/me"], home: home), ["Desktop", "Documents", "Downloads"])
        XCTAssertEqual(FolderAccess.promptedLocations(for: ["/Users/me/Pictures"], home: home), [])
        XCTAssertEqual(FolderAccess.promptedLocations(for: ["/Users/me/Documents/Tax"], home: home), ["Documents"])
        XCTAssertEqual(FolderAccess.promptedLocations(for: ["/Volumes/Photos SSD/2024", "/Volumes/Photos SSD"], home: home),
                       ["the drive \u{201C}Photos SSD\u{201D}"])
    }

    func testDeniedFoldersIncludeProtectedOnesInsideHome() {
        let denied: Set<String> = ["/Users/me/Desktop", "/Volumes/Old"]
        let status: (String) -> FolderAccess.Status = { p in
            if denied.contains(p) { return .denied }
            return p == "/Volumes/Gone" ? .missing : .ok
        }
        XCTAssertEqual(FolderAccess.deniedFolders(["/Users/me", "/Volumes/Old", "/Volumes/Gone"], home: "/Users/me", status: status),
                       ["/Users/me/Desktop", "/Volumes/Old"])
    }

    func testRealFolders() {
        let t = TempDir()
        XCTAssertEqual(FolderAccess.status(of: t.path), .ok)
        XCTAssertEqual(FolderAccess.status(of: t.path + "/nope"), .missing)
    }
}

final class DataProtectionTests: XCTestCase {
    func testIndexAndSettingsAreOwnerOnly() throws {
        let t = TempDir()
        let dbPath = "\(t.path)/index.sqlite"
        _ = try FileIndex(path: dbPath)
        let perms = (try FileManager.default.attributesOfItem(atPath: dbPath)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)
        let cfg = t.url.appendingPathComponent("config.json")
        try LibraryConfig().save(to: cfg)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: cfg.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        DataProtection.restrictFolder(t.path)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: t.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }
}

final class TodayCardTests: XCTestCase {
    func testOnlyCardsWithSomethingToDo() {
        let now = Date()
        var i = TodayInputs()
        i.backupConfigured = true
        i.lastBackup = now.addingTimeInterval(-3600)
        XCTAssertTrue(TodayCards.cards(i, now: now).isEmpty, "fresh backup and nothing else: no cards")

        i.documentsToSort = 12
        i.duplicateGroups = 3
        i.duplicateBytes = 5_000_000
        i.reviewCount = 2
        i.reviewBytes = 1000
        i.cloudOnly = 4
        let kinds = TodayCards.cards(i, now: now).map(\.kind)
        XCTAssertEqual(kinds, [.toSort, .duplicates, .review, .iCloud])
        XCTAssertEqual(TodayCards.cards(i, now: now).first?.target, .toSort)
    }

    func testBackupCards() {
        let now = Date()
        var i = TodayInputs()
        XCTAssertEqual(TodayCards.cards(i, now: now).first?.title, "No backup yet")
        i.backupConfigured = true
        XCTAssertEqual(TodayCards.cards(i, now: now).first?.title, "Make the first backup")
        i.lastBackup = now.addingTimeInterval(-10 * 86_400)
        XCTAssertEqual(TodayCards.cards(i, now: now).first?.title, "Last backup 10 days ago")
        i.lastBackup = now.addingTimeInterval(-3600)
        i.filesWaitingForBackup = 5
        let c = TodayCards.cards(i, now: now).first
        XCTAssertEqual(c?.title, "Last backup today")
        XCTAssertTrue(c?.detail.contains("5 files have only one copy") == true)
        XCTAssertEqual(c?.target, .backup)
    }

    func testTodayIsTheFirstLanding() {
        XCTAssertEqual(SidebarItem.restore(nil), .today)
        XCTAssertEqual(SidebarItem.restore("library"), .library, "a saved choice is kept")
    }
}

/// Phase 3: notification texts and the overdue-backup reminder.
final class NoticeTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    func testBackupOverdueOnlyWhenOldDriveAwayAndNotRecentlyReminded() {
        let old = now.addingTimeInterval(-8 * 86_400)
        XCTAssertNotNil(Notices.backupOverdue(configured: true, lastBackup: old, driveConnected: false, lastReminder: nil, now: now))
        XCTAssertEqual(Notices.backupOverdue(configured: true, lastBackup: old, driveConnected: false, lastReminder: nil, now: now)?.target, .backup)
        XCTAssertNil(Notices.backupOverdue(configured: true, lastBackup: old, driveConnected: true, lastReminder: nil, now: now), "drive plugged in")
        XCTAssertNil(Notices.backupOverdue(configured: true, lastBackup: now.addingTimeInterval(-3 * 86_400), driveConnected: false,
                                           lastReminder: nil, now: now), "recent backup")
        XCTAssertNil(Notices.backupOverdue(configured: false, lastBackup: nil, driveConnected: false, lastReminder: nil, now: now), "no backup set up")
        XCTAssertNil(Notices.backupOverdue(configured: true, lastBackup: old, driveConnected: false,
                                           lastReminder: now.addingTimeInterval(-3600), now: now), "reminded an hour ago")
        XCTAssertNotNil(Notices.backupOverdue(configured: true, lastBackup: nil, driveConnected: false,
                                              lastReminder: now.addingTimeInterval(-25 * 3600), now: now), "never backed up")
    }

    func testTexts() {
        XCTAssertEqual(Notices.backupFinished(copied: 0, checked: 40, failed: 0).body, "Everything was already backed up; 40 checked.")
        XCTAssertEqual(Notices.backupFinished(copied: 3, checked: 1, failed: 2).kind, .backupFailed)
        let n = Notices.automation(label: "Automation: Filed 3 documents", count: 3)
        XCTAssertEqual(n.title, "Hearthbox filed 3 files")
        XCTAssertEqual(n.body, "Filed 3 documents. History can undo it.")
        XCTAssertEqual(n.target, .history)
    }
}
