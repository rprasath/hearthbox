import Foundation

/// How many copies each file has, counted on separate physical drives: the library folder's drive,
/// the same content elsewhere in the library, and verified backup copies.
public struct ProtectionReport: Equatable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case familyPhotos, photos, videos, documents
        public var label: String {
            switch self {
            case .familyPhotos: return "Family photos"
            case .photos: return "Other photos"
            case .videos: return "Videos"
            case .documents: return "Documents"
            }
        }
    }

    public struct Tally: Equatable, Sendable {
        public var total = 0
        public var oneCopy = 0
        public var bytes: Int64 = 0
        public var oneCopyBytes: Int64 = 0
        public init() {}
    }

    /// A folder whose files have only one copy.
    public struct Folder: Equatable, Sendable, Identifiable {
        public var id: String { path }
        public let path: String
        public var files: Int
        public var bytes: Int64
    }

    public var total = 0
    public var oneCopy = 0
    public var groups: [Group: Tally] = [:]
    public var oneCopyFolders: [Folder] = []
    /// Files with only one copy because the drive holding their backup was not recorded yet
    /// (back up once with the drive plugged in to record it).
    public var unknownBackupDrives = 0

    public init() {}

    public var allProtected: Bool { total > 0 && oneCopy == 0 }

    /// "All 7,266 files have two copies" / "312 family photos have only one copy".
    public var headline: String {
        if total == 0 { return "No files yet" }
        if oneCopy == 0 { return "All \(total.formatted()) files have two copies" }
        // Name the most precious group with gaps.
        for g in Group.allCases {
            if let t = groups[g], t.oneCopy > 0, t.oneCopy == oneCopy {
                return "\(t.oneCopy.formatted()) \(g.label.lowercased()) have only one copy"
            }
        }
        return "\(oneCopy.formatted()) of \(total.formatted()) files have only one copy"
    }
}

public enum Protection {
    /// Counts copies. `physical` maps library and backup folders to their physical drive id
    /// (DriveStore.physicalByLocation); a folder missing from it counts as its own drive only when
    /// it is a library folder (backup folders not yet recorded do not count).
    public static func report(index: FileIndex, physical: [String: String], maxFolders: Int = 50) throws -> ProtectionReport {
        // Content (sha) → drives holding it.
        var drivesBySha: [String: Set<String>] = [:]
        struct F { let path: String; let root: String; let sha: String; let kind: String; let size: Int64 }
        var files: [F] = []
        for r in try index.db.query("SELECT path, root, sha256, kind, size FROM files WHERE kind IN ('photo','video','document')") {
            guard let p = r.string("path"), let root = r.string("root") else { continue }
            let f = F(path: p, root: root, sha: r.string("sha256") ?? "", kind: r.string("kind") ?? "", size: r.int("size") ?? 0)
            files.append(f)
            if !f.sha.isEmpty { drivesBySha[f.sha, default: []].insert(physical[root] ?? "root:" + root) }
        }
        var unknown = Set<String>()
        for table in ["backups", "backup_extras"] {
            for r in try index.db.query("SELECT path, dest_root, sha256 FROM \(table)") {
                guard let sha = r.string("sha256"), let dest = r.string("dest_root") else { continue }
                if let d = physical[dest] { drivesBySha[sha, default: []].insert(d) } else if let p = r.string("path") { unknown.insert(p) }
            }
        }
        let family = Set(try index.db.query("""
            SELECT DISTINCT f.path FROM faces f JOIN face_people p ON p.face_id = f.face_id
            """).compactMap { $0.string("path") })

        var rep = ProtectionReport()
        var folders: [String: ProtectionReport.Folder] = [:]
        for f in files {
            let group: ProtectionReport.Group
            switch f.kind {
            case "photo": group = family.contains(f.path) ? .familyPhotos : .photos
            case "video": group = .videos
            default: group = .documents
            }
            // A file not fingerprinted yet counts as one copy (its own).
            let copies = f.sha.isEmpty ? 1 : (drivesBySha[f.sha]?.count ?? 1)
            rep.total += 1
            rep.groups[group, default: .init()].total += 1
            rep.groups[group, default: .init()].bytes += f.size
            if copies < 2 {
                rep.oneCopy += 1
                rep.groups[group, default: .init()].oneCopy += 1
                rep.groups[group, default: .init()].oneCopyBytes += f.size
                if unknown.contains(f.path) { rep.unknownBackupDrives += 1 }
                let folder = (f.path as NSString).deletingLastPathComponent
                folders[folder, default: .init(path: folder, files: 0, bytes: 0)].files += 1
                folders[folder, default: .init(path: folder, files: 0, bytes: 0)].bytes += f.size
            }
        }
        rep.oneCopyFolders = Array(folders.values.sorted { ($0.files, $1.path) > ($1.files, $0.path) }.prefix(maxFolders))
        return rep
    }
}
