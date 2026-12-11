import Foundation

extension FileIndex {
    func migrateToVersion12() throws {
        // Files a companion Mac copied to the home Mac's Inbox ("sent home"), by content.
        try db.execute("""
            CREATE TABLE IF NOT EXISTS sent_home (
                sha256 TEXT PRIMARY KEY, path TEXT NOT NULL, dest_path TEXT NOT NULL, at REAL NOT NULL)
            """)
    }
}

/// Which Mac keeps the library. The home Mac (a Mac mini, an iMac) holds the one library and the
/// pool drives; a companion (a MacBook) sends its new photos and documents to the home Mac's Inbox.
public enum MacRole: String, Codable, Sendable, CaseIterable {
    case home, companion
}

public struct HomeMacSettings: Codable, Equatable, Sendable {
    /// nil: one Mac, nothing shared.
    public var role: MacRole?
    /// Companion: the home Mac's shared Inbox folder (as mounted here), and a bookmark to find it again.
    public var inboxPath: String?
    public var inboxBookmark: Data?
    /// "Share with my other Macs": the family key lives in the Keychain, this is only the switch.
    public var sharing = false
    public var sharingEpoch = 1
    public init() {}
}

/// Companion → home Mac: copies new photos, videos and documents into the shared Inbox, each
/// checked and journaled, and remembers them as "sent home".
public enum HomeInbox {
    /// `Inbox/<this Mac>/<yyyy-MM>/<name>` for files not sent home yet (by content), oldest first.
    public static func plan(_ files: [IndexedFile], inbox: String, macName: String, sent: Set<String>,
                            calendar: Calendar = .current) -> [OneLibrary.PlannedCopy] {
        let ym = DateFormatter(); ym.dateFormat = "yyyy-MM"; ym.calendar = calendar; ym.timeZone = calendar.timeZone
        var seen = Set<String>(), taken = Set<String>()
        var out: [OneLibrary.PlannedCopy] = []
        let wanted = files.filter { [.photo, .video, .document].contains($0.kind) && !$0.sha256.isEmpty && !$0.inCloud
            && !sent.contains($0.sha256) && !$0.path.hasPrefix(inbox + "/") && !$0.path.contains("/\(ReviewFolder.name)/") }
        for f in DuplicateFinder.rank(wanted).sorted(by: { ($0.captured ?? $0.modified) < ($1.captured ?? $1.modified) })
        where seen.insert(f.sha256).inserted {
            let folder = inbox + "/" + FileNames.sanitizeFolder(macName) + "/" + ym.string(from: f.captured ?? f.modified)
            let dest = FileMover.freePath(folder + "/" + f.name, taken: taken)
            taken.insert(dest)
            out.append(OneLibrary.PlannedCopy(from: f.path, to: dest, sha: f.sha256))
        }
        return out
    }

    public static func sent(index: FileIndex) throws -> Set<String> {
        Set(try index.db.query("SELECT sha256 FROM sent_home").compactMap { $0.string("sha256") })
    }

    /// Copies (checked, journaled: Undo takes the copies out of the Inbox) and marks them sent home.
    public static func send(_ plan: [OneLibrary.PlannedCopy], index: FileIndex, label: String,
                            isCancelled: () -> Bool = { false }) throws -> OneLibrary.CopyReport {
        let rep = try OneLibrary.copy(plan, index: index, label: label, isCancelled: isCancelled)
        let done = Set(rep.copiedPaths)
        for c in plan where done.contains(c.to) {
            try index.db.execute("INSERT OR REPLACE INTO sent_home (sha256, path, dest_path, at) VALUES (?,?,?,?)", [c.sha, c.from, c.to, Date()])
        }
        return rep
    }
}

/// Two Macs on one library: each writes a heartbeat into the shared folders and iCloud Drive. While
/// another Mac's heartbeat is fresh, automatic rules only suggest, so two Macs never file the same
/// files at once.
public enum Heartbeat {
    public struct Beat: Codable, Equatable, Sendable {
        public let mac: String
        public let name: String
        public let at: Date
    }

    public static let freshFor: TimeInterval = 600
    static let prefix = ".hearthbox-heartbeat-"

    /// iCloud Drive/Hearthbox, where both Macs signed in to the same Apple Account see it.
    public static func iCloudFolder(home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String? {
        let drive = home + "/Library/Mobile Documents/com~apple~CloudDocs"
        return FileManager.default.fileExists(atPath: drive) ? drive + "/Hearthbox" : nil
    }

    public static func write(to folders: [String], mac: String, name: String, now: Date = Date()) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(Beat(mac: mac, name: name, at: now)) else { return }
        for f in folders {
            try? FileManager.default.createDirectory(atPath: f, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: f + "/" + prefix + mac + ".json"), options: .atomic)
        }
    }

    /// Other Macs whose heartbeat in any of `folders` is under 10 minutes old.
    public static func others(in folders: [String], me: String, now: Date = Date()) -> [Beat] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        var latest: [String: Beat] = [:]
        for f in folders {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: f)) ?? [] where name.hasPrefix(prefix) {
                guard let d = FileManager.default.contents(atPath: f + "/" + name), let b = try? dec.decode(Beat.self, from: d),
                      b.mac != me else { continue }
                if (latest[b.mac]?.at ?? .distantPast) < b.at { latest[b.mac] = b }
            }
        }
        return latest.values.filter { now.timeIntervalSince($0.at) < freshFor && $0.at.timeIntervalSince(now) < freshFor }
            .sorted { $0.name < $1.name }
    }
}
