import CryptoKit
import Foundation

/// Content fingerprint (SHA-256) of a file. Two files with the same fingerprint are
/// byte-for-byte identical, which is also how backup copies are verified.
public enum Fingerprint {
    /// Reads the file in 1 MB chunks so large videos never sit fully in memory. A package (a Pages
    /// document saved as a folder) is fingerprinted from every file inside it, names included.
    public static func sha256(of url: URL) throws -> String {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return try packageSHA256(url)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 1 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func packageSHA256(_ url: URL) throws -> String {
        let root = url.standardizedFileURL.path
        var parts: [(String, String)] = []
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey])
        while let u = walker?.nextObject() as? URL {
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let rel = String(u.standardizedFileURL.path.dropFirst(root.count))
            parts.append((rel, try sha256(of: u)))
        }
        var hasher = SHA256()
        for (rel, h) in parts.sorted(by: { $0.0 < $1.0 }) { hasher.update(data: Data("\(rel)\0\(h)\n".utf8)) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Documents saved as packages: a folder that Finder shows and opens as one file.
public enum DocumentPackages {
    public static let extensions: Set<String> = ["pages", "key", "numbers", "rtfd"]

    public static func isDocument(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    /// Total size of the files inside, and the newest change to any of them.
    public static func stats(_ url: URL) -> (size: Int64, modified: Date) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        var size: Int64 = 0
        var newest = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
        while let u = walker?.nextObject() as? URL {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            size += Int64(v.fileSize ?? 0)
            if let m = v.contentModificationDate, m > newest { newest = m }
        }
        return (size, newest)
    }
}
