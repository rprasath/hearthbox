import Foundation

/// macOS asks before an app reads Desktop, Documents, Downloads and removable or network drives
/// ("Files and Folders" in Privacy & Security). Hearthbox explains this before the prompts appear and
/// notices when the answer was No, so it can show how to allow it.
public enum FolderAccess {
    /// Folders in the home folder that macOS protects with a prompt.
    public static let protectedHomeFolders = ["Desktop", "Documents", "Downloads"]

    public enum Status: Equatable, Sendable { case ok, denied, missing }

    /// Privacy & Security panes, opened with `NSWorkspace.open`.
    public static let filesAndFoldersURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!
    public static let fullDiskAccessURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// The places in these folders macOS will ask about: "Desktop", "Documents", "Downloads",
    /// and each drive under /Volumes ("the drive “Photos SSD”").
    public static func promptedLocations(for folders: [String], home: String) -> [String] {
        var out: [String] = []
        for name in protectedHomeFolders {
            let p = (home as NSString).appendingPathComponent(name)
            if folders.contains(where: { p == $0 || p.hasPrefix($0 + "/") || $0.hasPrefix(p + "/") }) { out.append(name) }
        }
        for f in folders where f.hasPrefix("/Volumes/") {
            let drive = f.split(separator: "/").dropFirst().first.map(String.init) ?? f
            let label = "the drive \u{201C}\(drive)\u{201D}"
            if !out.contains(label) { out.append(label) }
        }
        return out
    }

    /// Can Hearthbox list this folder? Reading a folder's contents triggers the macOS prompt the
    /// first time; after a No it fails with a permission error.
    public static func status(of path: String, fileManager fm: FileManager = .default) -> Status {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return .missing }
        do {
            _ = try fm.contentsOfDirectory(atPath: path)
            return .ok
        } catch let e as NSError {
            if e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoPermissionError { return .denied }
            if e.domain == NSPOSIXErrorDomain && (e.code == Int(EPERM) || e.code == Int(EACCES)) { return .denied }
            if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain,
               u.code == Int(EPERM) || u.code == Int(EACCES) { return .denied }
            return .denied
        }
    }

    /// Folders macOS refused: each chosen folder, and the protected folders inside a chosen one
    /// (a whole-Mac scan of the home folder still needs Desktop, Documents and Downloads allowed).
    public static func deniedFolders(_ folders: [String], home: String,
                                     status: (String) -> Status = { FolderAccess.status(of: $0) }) -> [String] {
        var out: [String] = []
        for f in folders {
            switch status(f) {
            case .denied: out.append(f); continue
            case .missing: continue
            case .ok: break
            }
            for name in protectedHomeFolders {
                let p = (home as NSString).appendingPathComponent(name)
                if p.hasPrefix(f + "/"), status(p) == .denied, !out.contains(p) { out.append(p) }
            }
        }
        return out
    }
}
