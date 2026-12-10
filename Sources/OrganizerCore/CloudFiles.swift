import Darwin
import Foundation

/// Files whose content lives only in iCloud (or another cloud provider): "Optimize Mac Storage"
/// keeps the name and size on the Mac and downloads the content when something opens it.
/// Hearthbox must never open such a file on its own, or a whole-Mac scan would download the
/// user's entire iCloud Drive. These files are indexed from their name, size and dates only.
public enum CloudFiles {
    /// `SF_DATALESS` in `st_flags`: the file has no local content (macOS 10.15+).
    public static let datalessFlag: UInt32 = 0x4000_0000

    /// The decision, from what the file system says: dataless flag, or an iCloud item not downloaded.
    /// `.downloaded` (an older local version) still has content on the Mac, so it counts as local.
    public static func isEvicted(flags: UInt32?, isUbiquitous: Bool?,
                                 downloadingStatus: URLUbiquitousItemDownloadingStatus?) -> Bool {
        if let flags, flags & datalessFlag != 0 { return true }
        if isUbiquitous == true, downloadingStatus == .notDownloaded { return true }
        return false
    }

    /// The file's BSD flags (one `lstat`, no content read).
    public static func flags(atPath path: String) -> UInt32? {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_flags : nil
    }

    /// Cheap check used while scanning: the dataless flag only (an `lstat`).
    public static func isEvicted(path: String) -> Bool {
        isEvicted(flags: flags(atPath: path), isUbiquitous: nil, downloadingStatus: nil)
    }

    /// Fuller check used right before reading a file's content: the flag, then iCloud's own status.
    public static func isEvictedNow(_ url: URL) -> Bool {
        if isEvicted(path: url.path) { return true }
        let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        return isEvicted(flags: nil, isUbiquitous: v?.isUbiquitousItem, downloadingStatus: v?.ubiquitousItemDownloadingStatus)
    }
}

extension FileIndex {
    /// Marks a file as only in iCloud (its content is never read) or back on the Mac.
    public func setCloud(_ inCloud: Bool, path: String) throws {
        try db.execute("UPDATE files SET cloud=? WHERE path=?", [inCloud ? 1 : 0, path])
    }

    /// Right before reading a file: if its content has left the Mac since the scan, the index is told
    /// (so no queue picks it again) and true is returned: skip it.
    public func skipIfInCloud(_ f: IndexedFile) -> Bool {
        if f.inCloud { return true }
        guard CloudFiles.isEvictedNow(f.url) else { return false }
        try? setCloud(true, path: f.path)
        return true
    }

    /// How many indexed files (of a kind) are only in iCloud.
    public func cloudCount(kind: FileKind? = nil) throws -> Int {
        let rows = kind == nil ? try db.query("SELECT COUNT(*) AS n FROM files WHERE cloud=1")
                               : try db.query("SELECT COUNT(*) AS n FROM files WHERE cloud=1 AND kind=?", [kind!.rawValue])
        return Int(rows.first?.int("n") ?? 0)
    }
}
