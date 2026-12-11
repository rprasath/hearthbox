import Foundation

/// What a Hearthbox notification says, and when one is due. The app posts them; the rules here are tested.
public struct Notice: Equatable, Sendable {
    public enum Kind: String, Sendable { case backupFinished, backupFailed, automation, backupOverdue, importantDate, poolDriveMissing, iCloudRelief }
    public var kind: Kind
    public var title: String
    public var body: String
    /// The screen a click opens.
    public var target: SidebarItem

    public init(kind: Kind, title: String, body: String, target: SidebarItem) {
        self.kind = kind
        self.title = title
        self.body = body
        self.target = target
    }
}

public enum Notices {
    /// A backup older than this, with the drive not plugged in, earns a reminder.
    public static let overdueDays = 7.0
    /// At most one reminder a day.
    public static let overdueRepeatHours = 24.0

    public static func backupFinished(copied: Int, checked: Int, failed: Int) -> Notice {
        if failed > 0 {
            return Notice(kind: .backupFailed, title: "Backup finished with problems",
                          body: "\(failed.formatted()) file\(failed == 1 ? "" : "s") could not be copied. \(copied.formatted()) copied.",
                          target: .backup)
        }
        let what = copied == 0 ? "Everything was already backed up" : "\(copied.formatted()) file\(copied == 1 ? "" : "s") copied"
        return Notice(kind: .backupFinished, title: "Backup finished", body: "\(what); \(checked.formatted()) checked.", target: .backup)
    }

    /// Copies wait for a pool drive that is not plugged in.
    public static func poolDriveMissing(_ drives: [String], waiting: Int) -> Notice? {
        guard waiting > 0, let first = drives.first else { return nil }
        let name = drives.count == 1 ? "\u{201C}\(first)\u{201D}" : "your pool drives"
        return Notice(kind: .poolDriveMissing, title: "Plug in \(name)",
                      body: "\(waiting.formatted()) file\(waiting == 1 ? " waits" : "s wait") for a second copy on \(name).", target: .protection)
    }

    /// The monthly iCloud suggestion ("14 GB of videos from last year are ready to archive").
    public static func iCloudRelief(_ c: [ReliefCategory: [ReliefItem]]) -> Notice? {
        let ticked = ReliefCategory.allCases.filter(\.onByDefault)
        let total = ticked.reduce(Int64(0)) { $0 + ICloudRelief.total(c[$1] ?? []) }
        guard total >= 1_000_000_000 else { return nil }
        let videos = ICloudRelief.total(c[.largeOldVideos] ?? [])
        let gb = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        let title = videos * 2 > total ? "\(ByteCountFormatter.string(fromByteCount: videos, countStyle: .file)) of old videos are ready to archive"
                                       : "\(gb) could leave iCloud"
        return Notice(kind: .iCloudRelief, title: title,
                      body: "Archive them to your library and backup pool, then free the space in iCloud. Nothing is removed without two copies.",
                      target: .iCloudSpace)
    }

    public static func backupFailed(_ reason: String) -> Notice {
        Notice(kind: .backupFailed, title: "Backup failed", body: reason, target: .backup)
    }

    public static func automation(label: String, count: Int) -> Notice {
        let text = label.hasPrefix("Automation: ") ? String(label.dropFirst("Automation: ".count)) : label
        return Notice(kind: .automation, title: "Hearthbox filed \(count.formatted()) file\(count == 1 ? "" : "s")",
                      body: text + ". History can undo it.", target: .history)
    }

    /// Important dates coming up: one notice, the soonest first.
    public static func importantDates(_ lines: [String]) -> Notice? {
        guard let first = lines.first else { return nil }
        if lines.count == 1 { return Notice(kind: .importantDate, title: "Coming up", body: first, target: .today) }
        return Notice(kind: .importantDate, title: "\(lines.count) dates coming up",
                      body: lines.prefix(3).joined(separator: "\n") + (lines.count > 3 ? "\n…" : ""), target: .today)
    }

    /// The reminder, or nil when it is not due: a backup is set up, the last one is over 7 days
    /// old (or never ran), the drive is not plugged in, and no reminder went out in the last day.
    public static func backupOverdue(configured: Bool, lastBackup: Date?, driveConnected: Bool, lastReminder: Date?,
                                     now: Date = Date()) -> Notice? {
        guard configured, !driveConnected else { return nil }
        if let last = lastBackup, now.timeIntervalSince(last) < overdueDays * 86_400 { return nil }
        if let r = lastReminder, now.timeIntervalSince(r) < overdueRepeatHours * 3600 { return nil }
        let days = lastBackup.map { Int(now.timeIntervalSince($0) / 86_400) }
        return Notice(kind: .backupOverdue, title: "Time to back up",
                      body: (days.map { "Your last backup was \($0) days ago." } ?? "Nothing is backed up yet.")
                        + " Plug in your backup drive and Hearthbox does the rest.",
                      target: .backup)
    }
}
