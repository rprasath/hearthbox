import Foundation

/// What the Today screen knows, gathered from lists the app already holds (no scans).
public struct TodayInputs: Sendable {
    public var documentsToSort = 0
    public var duplicateGroups = 0
    public var duplicateBytes: Int64 = 0
    public var similarStacks = 0
    public var reviewCount = 0
    public var reviewBytes: Int64 = 0
    public var backupConfigured = false
    public var backupDriveConnected = false
    public var lastBackup: Date?
    public var filesWaitingForBackup = 0
    public var cloudOnly = 0
    /// Files Automations rules suggest filing (Suggest mode).
    public var inboxSuggestions = 0
    /// Folder photos also in the Apple Photos library.
    public var alreadyInPhotos = 0
    /// What iCloud relief would free with the categories ticked by default.
    public var iCloudReliefBytes: Int64 = 0
    /// On a companion Mac: the home Mac's last check, or files not sent home yet.
    public var homeMacLine: String?
    /// Library files only in iCloud that Hearthbox is downloading for backup.
    public var libraryCloudOnly = 0
    /// "Photos" or "Videos" when that library folder is inside iCloud (better kept outside).
    public var mediaBaseInICloud: String?
    public init() {}
}

/// One card on the Today screen: what needs doing and the screen that does it.
public struct TodayCard: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case toSort, automations, alreadyInPhotos, duplicates, similar, review, backup, iCloud, homeMac, libraryPlace }
    public var id: Kind { kind }
    public let kind: Kind
    public let title: String
    public let detail: String
    public let button: String
    public let target: SidebarItem
}

public enum TodayCards {
    /// A backup older than this is worth a card.
    public static let staleBackupDays = 7.0

    /// The cards with something to do, most useful first. Cards with nothing to do are left out.
    public static func cards(_ i: TodayInputs, now: Date = Date()) -> [TodayCard] {
        var out: [TodayCard] = []
        func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
        func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

        if !i.backupConfigured {
            out.append(TodayCard(kind: .backup, title: "No backup yet", detail: "Choose an external drive to keep a second copy of everything.",
                                 button: "Set Up Backup", target: .backup))
        } else if let last = i.lastBackup, now.timeIntervalSince(last) > staleBackupDays * 86_400 || i.filesWaitingForBackup > 0 {
            let days = Int(now.timeIntervalSince(last) / 86_400)
            let age = days < 1 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"
            let waiting = i.filesWaitingForBackup > 0 ? " \(plural(i.filesWaitingForBackup, "file has", "files have")) only one copy." : ""
            out.append(TodayCard(kind: .backup, title: "Last backup \(age)", detail: (i.backupDriveConnected ? "Your backup drive is connected." : "Plug in your backup drive.") + waiting,
                                 button: "Open Backup", target: .backup))
        } else if i.lastBackup == nil {
            out.append(TodayCard(kind: .backup, title: "Make the first backup", detail: "Your backup drive is chosen; nothing is copied yet.",
                                 button: "Open Backup", target: .backup))
        }
        if i.documentsToSort > 0 {
            out.append(TodayCard(kind: .toSort, title: plural(i.documentsToSort, "document to sort", "documents to sort"),
                                 detail: "The AI suggested a folder and a clear name for each. Approve the ones you like.",
                                 button: "Sort Documents", target: .toSort))
        }
        if i.inboxSuggestions > 0 {
            out.append(TodayCard(kind: .automations, title: plural(i.inboxSuggestions, "new file to file", "new files to file"),
                                 detail: "Your Automations rules matched files in Downloads, Desktop or your inbox. Approve them in one go.",
                                 button: "Review Suggestions", target: .automations))
        }
        if i.duplicateGroups > 0 {
            out.append(TodayCard(kind: .duplicates, title: "\(size(i.duplicateBytes)) in duplicates",
                                 detail: "\(plural(i.duplicateGroups, "file has", "files have")) extra copies. Extras go to Review, never deleted.",
                                 button: "Review Duplicates", target: .photoDuplicates))
        }
        if i.alreadyInPhotos > 0 {
            out.append(TodayCard(kind: .alreadyInPhotos, title: plural(i.alreadyInPhotos, "folder photo is already in Photos", "folder photos are already in Photos"),
                                 detail: "Same date, size and picture as an item in your Apple Photos library. The folder copies can go to Review.",
                                 button: "Review Copies", target: .photoDuplicates))
        }
        if i.similarStacks > 0 {
            out.append(TodayCard(kind: .similar, title: plural(i.similarStacks, "set of similar shots", "sets of similar shots"),
                                 detail: "Bursts and near-identical photos, with the best one picked.",
                                 button: "Pick the Best", target: .similar))
        }
        if i.reviewCount > 0 {
            out.append(TodayCard(kind: .review, title: "\(size(i.reviewBytes)) parked in Review",
                                 detail: "\(plural(i.reviewCount, "file waits", "files wait")) for you to restore it or move it to the Trash.",
                                 button: "Open Review", target: .review))
        }
        if let line = i.homeMacLine {
            out.insert(TodayCard(kind: .homeMac, title: line, detail: "Your home Mac keeps the library and its backup pool.",
                                 button: "Two Macs", target: .oneLibrary), at: 0)
        }
        if i.iCloudReliefBytes >= 1_000_000_000 {
            out.append(TodayCard(kind: .iCloud, title: "\(size(i.iCloudReliefBytes)) could leave iCloud",
                                 detail: "Old videos, bursts, screenshots and duplicates: archived to your library and backup pool first, then removed from iCloud.",
                                 button: "Free iCloud Space", target: .iCloudSpace))
        }
        if let kind = i.mediaBaseInICloud {
            out.append(TodayCard(kind: .libraryPlace, title: "Your \(kind) folder is in iCloud",
                                 detail: "\(kind) fill an iCloud plan quickly. A folder outside iCloud, on a drive that stays connected, keeps them safe with the backup pool and leaves iCloud for documents.",
                                 button: "Choose Folders", target: .oneLibrary))
        }
        if i.cloudOnly > 0 {
            let lib = min(i.libraryCloudOnly, i.cloudOnly)
            let other = i.cloudOnly - lib
            let detail = lib == 0
                ? "Hearthbox knows them by name and date and doesn't download them, so they are not checked for duplicates or backed up."
                : "\(plural(lib, "is", "are")) in your library: Hearthbox downloads those a few at a time so the backup pool can copy them."
                  + (other > 0 ? " The other \(other.formatted()) stay in iCloud and are not backed up." : "")
            out.append(TodayCard(kind: .iCloud, title: plural(i.cloudOnly, "file is only in iCloud", "files are only in iCloud"),
                                 detail: detail, button: "Show Library", target: .library))
        }
        return out
    }
}
