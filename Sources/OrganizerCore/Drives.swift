import DiskArbitration
import Foundation
import IOKit

// MARK: Schema version 10

extension FileIndex {
    /// Version 10: drives by volume UUID and physical disk, and where each library folder and backup
    /// folder sits on its drive (so a copy still counts while its drive is unplugged or renamed).
    func migrateToVersion10() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS drives (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, physical_id TEXT NOT NULL, capacity INTEGER NOT NULL DEFAULT 0,
                free INTEGER NOT NULL DEFAULT 0, last_seen REAL NOT NULL, role TEXT NOT NULL DEFAULT 'other',
                mount_path TEXT NOT NULL DEFAULT '', internal INTEGER NOT NULL DEFAULT 0)
            """)
        // A folder Hearthbox uses (library folder or backup folder), as drive id + path on that drive.
        try db.execute("""
            CREATE TABLE IF NOT EXISTS drive_locations (
                path TEXT PRIMARY KEY, kind TEXT NOT NULL, drive_id TEXT NOT NULL, rel TEXT NOT NULL, updated REAL NOT NULL)
            """)
    }
}

/// A drive as Hearthbox knows it. Two volumes on one physical disk share `physicalID`; the Mac's
/// internal disk is one drive; a folder kept in sync by iCloud Drive or another cloud service counts as
/// that service.
public struct DriveRecord: Identifiable, Hashable, Sendable {
    public enum Role: String, Sendable, CaseIterable { case library, pool, source, other }
    public let id: String
    public var name: String
    public var physicalID: String
    public var capacity: Int64
    public var free: Int64
    public var lastSeen: Date
    public var role: Role
    public var mountPath: String
    public var isInternal: Bool

    public init(id: String, name: String, physicalID: String, capacity: Int64 = 0, free: Int64 = 0, lastSeen: Date = Date(),
                role: Role = .other, mountPath: String = "", isInternal: Bool = false) {
        self.id = id; self.name = name; self.physicalID = physicalID; self.capacity = capacity; self.free = free
        self.lastSeen = lastSeen; self.role = role; self.mountPath = mountPath; self.isInternal = isInternal
    }

    public var isCloud: Bool { physicalID.hasPrefix("cloud:") }
    public var isMounted: Bool { isCloud || isInternal || FileManager.default.fileExists(atPath: mountPath) }
}

/// What the system says about the drive holding a path.
public struct VolumeFacts: Equatable, Sendable {
    public var volumeUUID: String
    public var name: String
    public var mountPath: String
    public var physicalID: String
    public var capacity: Int64
    public var free: Int64
    public var isInternal: Bool
    public init(volumeUUID: String, name: String, mountPath: String, physicalID: String, capacity: Int64 = 0, free: Int64 = 0, isInternal: Bool = false) {
        self.volumeUUID = volumeUUID; self.name = name; self.mountPath = mountPath; self.physicalID = physicalID
        self.capacity = capacity; self.free = free; self.isInternal = isInternal
    }
}

public protocol VolumeProbing: Sendable {
    func facts(for path: String) -> VolumeFacts?
    /// Every drive plugged in now (not this Mac's own disk).
    func mounted() -> [VolumeFacts]
}

/// This Mac's stable id (kept in Application Support), for telling Macs apart later.
public enum MacID {
    public static func current(in dir: URL = LibraryConfig.supportDirectory) -> String {
        let url = dir.appendingPathComponent("mac-id")
        if let s = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        let id = UUID().uuidString
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? id.write(to: url, atomically: true, encoding: .utf8)
        return id
    }
}

/// Reads volumes from the system: volume UUID from Foundation, physical disk from DiskArbitration.
public struct SystemVolumeProbe: VolumeProbing {
    public let macID: String
    public let home: String
    /// Desktop and Documents when iCloud syncs them: their files are in iCloud Drive too.
    public let syncedFolders: [String]
    public init(macID: String = MacID.current(), home: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path) {
        self.macID = macID; self.home = home
        self.syncedFolders = LibraryBases.syncedFolders(home: home)
    }

    /// iCloud Drive (also Desktop & Documents when synced) and File Provider folders (Google Drive,
    /// Dropbox, OneDrive…) count as their service.
    public static func cloudService(for path: String, home: String, syncedFolders: [String] = []) -> String? {
        if LibraryBases.isICloud(path, home: home, syncedFolders: syncedFolders) { return "iCloud Drive" }
        let cs = home + "/Library/CloudStorage/"
        if path.hasPrefix(cs) {
            let folder = path.dropFirst(cs.count).split(separator: "/").first.map(String.init) ?? "Cloud"
            return folder.split(separator: "-").first.map(String.init) ?? folder
        }
        return nil
    }

    public func facts(for path: String) -> VolumeFacts? {
        if let service = Self.cloudService(for: path, home: home, syncedFolders: syncedFolders) {
            return VolumeFacts(volumeUUID: "cloud:" + service, name: service, mountPath: "", physicalID: "cloud:" + service)
        }
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeUUIDStringKey, .volumeNameKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeIsInternalKey]
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys), let vol = v.volume else { return nil }
        let mount = vol.standardizedFileURL.path
        let uuid = v.volumeUUIDString ?? "path:" + mount
        let isInternal = v.volumeIsInternal ?? (mount == "/" || mount.hasPrefix("/System/Volumes"))
        let free = max(v.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v.volumeAvailableCapacity ?? 0))
        let physical = isInternal ? "mac:" + macID : (Self.physicalDiskID(mountPath: mount, volumeUUID: uuid) ?? "volume:" + uuid)
        return VolumeFacts(volumeUUID: isInternal ? "mac:" + macID : uuid, name: isInternal ? "This Mac" : (v.volumeName ?? (mount as NSString).lastPathComponent),
                           mountPath: isInternal ? "/" : mount, physicalID: physical, capacity: Int64(v.volumeTotalCapacity ?? 0),
                           free: free, isInternal: isInternal)
    }

    public func mounted() -> [VolumeFacts] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsInternalKey], options: []) ?? []
        return urls.filter { $0.path.hasPrefix("/Volumes/") }.compactMap { facts(for: $0.standardizedFileURL.path) }.filter { !$0.isInternal }
    }

    /// SMART status of the disk under a mounted volume: "Verified", "Failing", "Not Supported" (nil if unknown).
    public static func smartStatus(mountPath: String) -> String? {
        ProcessGuard.willRun("diskutil")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = ["info", "-plist", mountPath]
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])?["SMARTStatus"] as? String
    }

    /// The physical disk under a mounted volume: an APFS volume's container is followed to its
    /// physical store, then the whole disk's serial number (or model and size) names it.
    /// Asked once per mounted volume (until it is unplugged), one at a time.
    static let physicalLock = NSLock()
    nonisolated(unsafe) static var physicalCache: [String: String] = [:]

    /// `volumeUUID` keys the cache, so another drive later mounted under the same name is read afresh.
    public static func physicalDiskID(mountPath: String, volumeUUID: String? = nil) -> String? {
        physicalLock.lock(); defer { physicalLock.unlock() }
        let key = mountPath + "|" + (volumeUUID ?? "")
        if volumeUUID != nil, let c = physicalCache[key] { return c }
        let id = readPhysicalDiskID(mountPath: mountPath)
        if let id, volumeUUID != nil { physicalCache[key] = id }
        return id
    }

    static func readPhysicalDiskID(mountPath: String) -> String? {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, URL(fileURLWithPath: mountPath) as CFURL),
              let bsd = DADiskGetBSDName(disk).map({ String(cString: $0) }) else { return nil }
        // APFS: volumes live in a synthesized disk; its physical store is a partition of the real disk.
        let store = apfsPhysicalStore(bsd) ?? bsd
        guard let storeDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, store),
              let whole = DADiskCopyWholeDisk(storeDisk) else { return nil }
        let desc = DADiskCopyDescription(whole) as? [CFString: Any] ?? [:]
        let model = (desc[kDADiskDescriptionDeviceModelKey] as? String)?.trimmingCharacters(in: .whitespaces) ?? "Disk"
        let size = (desc[kDADiskDescriptionMediaSizeKey] as? NSNumber)?.int64Value ?? 0
        let media = DADiskCopyIOMedia(whole)
        defer { if media != 0 { IOObjectRelease(media) } }
        if media != 0 {
            for key in ["Serial Number", "USB Serial Number", "kUSBSerialNumberString"] {
                if let s = IORegistryEntrySearchCFProperty(media, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                                           IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? String,
                   !s.trimmingCharacters(in: .whitespaces).isEmpty {
                    return "serial:" + s.trimmingCharacters(in: .whitespaces)
                }
            }
        }
        // No serial (a disk image or some enclosures): model, size and the disk's media UUID if it has one.
        let mediaUUID = (desc[kDADiskDescriptionMediaUUIDKey]).map { CFUUIDCreateString(nil, ($0 as! CFUUID)) as String } ?? ""
        let wholeBSD = DADiskGetBSDName(whole).map { String(cString: $0) } ?? ""
        return "disk:\(model)|\(size)|" + (mediaUUID.isEmpty ? wholeBSD : mediaUUID)
    }

    /// The partition under an APFS volume (its container's physical store), from the I/O Registry:
    /// no subprocess, so it is safe anywhere (a `diskutil` run waited on inside a screen update
    /// crashed 1.1.0).
    static func apfsPhysicalStore(_ bsd: String) -> String? {
        guard let match = IOBSDNameMatching(kIOMainPortDefault, 0, bsd) else { return nil }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        var entry = media
        IOObjectRetain(entry)
        // Up the service plane: the first IOMedia that is not APFS's own (synthesized) media.
        for _ in 0..<16 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            IOObjectRelease(entry)
            entry = parent
            if IOObjectConformsTo(entry, "IOMedia") != 0 && IOObjectConformsTo(entry, "AppleAPFSMedia") == 0
                && IOObjectConformsTo(entry, "AppleAPFSVolume") == 0,
               let name = IORegistryEntryCreateCFProperty(entry, "BSD Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
               name != bsd {
                IOObjectRelease(entry)
                return name
            }
        }
        IOObjectRelease(entry)
        return nil
    }
}

public enum DriveStore {
    /// Records the drive holding each folder Hearthbox uses, and where the folder is on it.
    /// Folders on drives that are not plugged in keep their last record.
    public static func refresh(index: FileIndex, sources: [String], libraryPath: String?, backups: [String],
                               probe: VolumeProbing, now: Date = Date()) throws {
        try refresh(index: index, sources: sources, libraryPaths: libraryPath.map { [$0] } ?? [], backups: backups, probe: probe, now: now)
    }

    /// `libraryPaths`: the library's bases (and library folder), wherever each is.
    public static func refresh(index: FileIndex, sources: [String], libraryPaths: [String], backups: [String],
                               probe: VolumeProbing, now: Date = Date()) throws {
        var roles: [String: DriveRecord.Role] = [:]
        func note(_ path: String, kind: String, role: DriveRecord.Role) throws {
            guard FileManager.default.fileExists(atPath: path) || probe is FakeVolumeProbe, let f = probe.facts(for: path) else { return }
            let rel = f.mountPath.isEmpty || f.mountPath == "/" ? path : String(path.dropFirst(f.mountPath.count))
            try index.db.execute("INSERT OR REPLACE INTO drive_locations (path, kind, drive_id, rel, updated) VALUES (?,?,?,?,?)",
                                 [path, kind, f.volumeUUID, rel, now])
            // The most important role wins: library > pool > source.
            let order: [DriveRecord.Role] = [.library, .pool, .source, .other]
            let old = roles[f.volumeUUID] ?? .other
            let best = order.firstIndex(of: role)! < order.firstIndex(of: old)! ? role : old
            roles[f.volumeUUID] = best
            try index.db.execute("""
                INSERT INTO drives (id, name, physical_id, capacity, free, last_seen, role, mount_path, internal) VALUES (?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET name=excluded.name, physical_id=excluded.physical_id, capacity=excluded.capacity,
                    free=excluded.free, last_seen=excluded.last_seen, role=excluded.role, mount_path=excluded.mount_path, internal=excluded.internal
                """, [f.volumeUUID, f.name, f.physicalID, f.capacity, f.free, now, best.rawValue, f.mountPath, f.isInternal ? 1 : 0])
        }
        for l in libraryPaths { try note(l, kind: "source", role: .library) }
        for s in sources where !libraryPaths.contains(s) { try note(s, kind: "source", role: .source) }
        for b in backups { try note(b, kind: "backup", role: .pool) }
    }

    public static func all(index: FileIndex) throws -> [DriveRecord] {
        try index.db.query("SELECT * FROM drives ORDER BY internal DESC, name").map { r in
            DriveRecord(id: r.string("id") ?? "", name: r.string("name") ?? "", physicalID: r.string("physical_id") ?? "",
                        capacity: r.int("capacity") ?? 0, free: r.int("free") ?? 0,
                        lastSeen: r.date("last_seen") ?? .distantPast,
                        role: DriveRecord.Role(rawValue: r.string("role") ?? "") ?? .other,
                        mountPath: r.string("mount_path") ?? "", isInternal: (r.int("internal") ?? 0) != 0)
        }
    }

    /// Folder path → physical drive id, for library folders and backup folders.
    public static func physicalByLocation(index: FileIndex) throws -> [String: String] {
        var out: [String: String] = [:]
        for r in try index.db.query("SELECT l.path, d.physical_id FROM drive_locations l JOIN drives d ON d.id = l.drive_id") {
            if let p = r.string("path"), let d = r.string("physical_id") { out[p] = d }
        }
        return out
    }

    /// Where a folder is on its drive: (drive id, path on the drive).
    public static func location(of path: String, index: FileIndex) throws -> (driveID: String, rel: String)? {
        try index.db.query("SELECT drive_id, rel FROM drive_locations WHERE path=?", [path]).first.flatMap { r in
            guard let d = r.string("drive_id"), let rel = r.string("rel") else { return nil }
            return (d, rel)
        }
    }
}

/// For tests: volumes made up from path prefixes. A volume whose folder is missing is unplugged.
/// With `measureFree`, free space is the capacity minus what is in the folder.
public struct FakeVolumeProbe: VolumeProbing {
    public var volumes: [VolumeFacts]
    public var measureFree: Bool
    public init(_ volumes: [VolumeFacts], measureFree: Bool = false) { self.volumes = volumes; self.measureFree = measureFree }
    public func facts(for path: String) -> VolumeFacts? {
        guard var f = volumes.filter({ $0.mountPath.isEmpty ? false : (path == $0.mountPath || path.hasPrefix($0.mountPath == "/" ? "/" : $0.mountPath + "/")) })
            .max(by: { $0.mountPath.count < $1.mountPath.count }) else { return nil }
        if measureFree && !f.isInternal {
            f.free = max(0, f.capacity - FakeVolumeProbe.used(f.mountPath))
        }
        return f
    }
    public func mounted() -> [VolumeFacts] {
        volumes.filter { !$0.isInternal && FileManager.default.fileExists(atPath: $0.mountPath) }.compactMap { facts(for: $0.mountPath) }
    }
    static func used(_ path: String) -> Int64 {
        guard let e = FileManager.default.enumerator(atPath: path) else { return 0 }
        var n: Int64 = 0
        while let rel = e.nextObject() as? String {
            if let a = try? FileManager.default.attributesOfItem(atPath: path + "/" + rel), (a[.type] as? FileAttributeType) == .typeRegular {
                n += (a[.size] as? NSNumber)?.int64Value ?? 0
            }
        }
        return n
    }
}

/// Subprocesses (diskutil, unzip) are waited on, so they must never run on the main thread: a
/// nested run loop inside a screen update crashed 1.1.0. Counted for tests; asserted in debug builds.
public enum ProcessGuard {
    static let lock = NSLock()
    nonisolated(unsafe) static var count = 0
    public static var runs: Int { lock.withLock { count } }

    public static func willRun(_ name: String) {
        lock.withLock { count += 1 }
        assert(!Thread.isMainThread, "\(name) must not run on the main thread")
    }
}
