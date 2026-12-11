import CommonCrypto
import CryptoKit
import Foundation

/// Multiple Macs on one family library. Each Mac appends encrypted entries to its own log in
/// iCloud Drive/Hearthbox/<mac-id>/ and reads the others'. Entries carry small shared facts
/// (family profiles, rules, topic list, History, pool drives, protection, owners, requests); file
/// indexes are never shared. The newest write of each key wins (hybrid logical clock).
public struct HLC: Codable, Comparable, Hashable, Sendable {
    public var wall: Int64
    public var counter: Int
    public var mac: String
    public init(wall: Int64, counter: Int, mac: String) { self.wall = wall; self.counter = counter; self.mac = mac }
    public static func < (a: HLC, b: HLC) -> Bool { (a.wall, a.counter, a.mac) < (b.wall, b.counter, b.mac) }
}

/// Hybrid logical clock: wall time, bumped past anything seen from other Macs.
public final class HybridClock: @unchecked Sendable {
    private var last: HLC
    private let lock = NSLock()
    private let wall: () -> Int64
    public init(mac: String, wall: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.last = HLC(wall: 0, counter: 0, mac: mac)
        self.wall = wall
    }
    public func now() -> HLC {
        lock.withLock {
            let w = wall()
            if w > last.wall { last = HLC(wall: w, counter: 0, mac: last.mac) } else { last.counter += 1 }
            return last
        }
    }
    public func observe(_ remote: HLC) {
        lock.withLock {
            if remote.wall > last.wall || (remote.wall == last.wall && remote.counter > last.counter) {
                last = HLC(wall: remote.wall, counter: remote.counter, mac: last.mac)
            }
        }
    }
}

public struct SharedEntry: Codable, Equatable, Sendable {
    public var key: String
    /// JSON text; nil deletes the key.
    public var value: String?
    public var at: HLC
    public init(key: String, value: String?, at: HLC) { self.key = key; self.value = value; self.at = at }
}

public enum SharedStateError: Error, Equatable {
    case wrongPassphrase
    case newerKey(epoch: Int)
}

/// The family key: PBKDF2-SHA256 from the passphrase and a shared salt, then HKDF per epoch.
public enum FamilyKey {
    public static let iterations: UInt32 = 200_000

    public static func derive(passphrase: String, salt: Data, epoch: Int, iterations: UInt32 = iterations) -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        let pw = Array(passphrase.utf8)
        _ = salt.withUnsafeBytes { s in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                 s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &out, out.count)
        }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: out), salt: salt,
                                      info: Data("hearthbox-shared-log-v1-epoch-\(epoch)".utf8), outputByteCount: 32)
    }
}

/// The shared folder: `salt-<epoch>` (random, made by the first Mac) and one folder per Mac with
/// `log` (one sealed entry per line) and `keycheck` (proves the key without revealing it).
public struct SharedFolder: Sendable {
    public let root: URL
    public let mac: String
    public init(root: URL, mac: String) { self.root = root; self.mac = mac }

    static let check = Data("hearthbox-keycheck".utf8)
    var myDir: URL { root.appendingPathComponent(mac) }

    /// The newest epoch's salt (created when there is none yet).
    public func salt(epoch: Int? = nil, create: Bool = true) throws -> (epoch: Int, salt: Data)? {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let epochs = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .compactMap { $0.hasPrefix("salt-") ? Int($0.dropFirst(5)) : nil }
        let e = epoch ?? epochs.max() ?? 1
        let url = root.appendingPathComponent("salt-\(e)")
        if let d = try? Data(contentsOf: url) { return (e, d) }
        guard create else { return nil }
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        try Data(bytes).write(to: url, options: .withoutOverwriting)
        return (e, try Data(contentsOf: url))
    }

    public var latestEpoch: Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap { $0.hasPrefix("salt-") ? Int($0.dropFirst(5)) : nil }.max() ?? 1
    }

    /// Checks the key against any Mac's keycheck of that epoch; writes ours.
    public func verify(_ key: SymmetricKey, epoch: Int) throws {
        for dir in macDirs() {
            let url = root.appendingPathComponent(dir).appendingPathComponent("keycheck-\(epoch)")
            guard let d = try? Data(contentsOf: url) else { continue }
            guard let box = try? ChaChaPoly.SealedBox(combined: d), (try? ChaChaPoly.open(box, using: key)) == Self.check else {
                throw SharedStateError.wrongPassphrase
            }
        }
        try FileManager.default.createDirectory(at: myDir, withIntermediateDirectories: true)
        try ChaChaPoly.seal(Self.check, using: key).combined.write(to: myDir.appendingPathComponent("keycheck-\(epoch)"))
    }

    public func macDirs() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { name in
            var isDir: ObjCBool = false
            return !name.hasPrefix(".") && FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    /// Appends entries to this Mac's log (never rewrites the others').
    public func append(_ entries: [SharedEntry], key: SymmetricKey, epoch: Int) throws {
        guard !entries.isEmpty else { return }
        try FileManager.default.createDirectory(at: myDir, withIntermediateDirectories: true)
        let url = myDir.appendingPathComponent("log-\(epoch)")
        var text = ""
        for e in entries {
            let sealed = try ChaChaPoly.seal(try JSONEncoder().encode(e), using: key).combined
            text += sealed.base64EncodedString() + "\n"
        }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: Data(text.utf8))
        } else {
            try Data(text.utf8).write(to: url)
        }
    }

    public struct ReadResult: Sendable {
        public var entries: [SharedEntry] = []
        /// Lines that did not open with this key (another passphrase, or damaged).
        public var unreadable = 0
    }

    /// Every Mac's entries of this epoch.
    public func readAll(key: SymmetricKey, epoch: Int) -> ReadResult {
        var r = ReadResult()
        for dir in macDirs() {
            guard let text = try? String(contentsOf: root.appendingPathComponent(dir).appendingPathComponent("log-\(epoch)"), encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                guard let d = Data(base64Encoded: String(line)), let box = try? ChaChaPoly.SealedBox(combined: d),
                      let plain = try? ChaChaPoly.open(box, using: key), let e = try? JSONDecoder().decode(SharedEntry.self, from: plain),
                      e.at.mac == dir else { r.unreadable += 1; continue }
                r.entries.append(e)
            }
        }
        return r
    }

    /// New key: this Mac's latest entries re-encrypted under it, in a new epoch. Other Macs then ask
    /// for the new passphrase.
    public func rotate(oldKey: SymmetricKey, oldEpoch: Int, passphrase: String) throws -> (key: SymmetricKey, epoch: Int) {
        let mine = SharedMerge.latest(readAll(key: oldKey, epoch: oldEpoch).entries.filter { $0.at.mac == mac })
        let epoch = latestEpoch + 1
        guard let (_, salt) = try self.salt(epoch: epoch) else { throw CocoaError(.fileWriteUnknown) }
        let key = FamilyKey.derive(passphrase: passphrase, salt: salt, epoch: epoch)
        try verify(key, epoch: epoch)
        try append(Array(mine.values).sorted { $0.at < $1.at }, key: key, epoch: epoch)
        return (key, epoch)
    }
}

public enum SharedMerge {
    /// The newest entry per key. Order of reading does not matter.
    public static func latest(_ entries: [SharedEntry]) -> [String: SharedEntry] {
        var out: [String: SharedEntry] = [:]
        for e in entries where out[e.key].map({ $0.at < e.at }) ?? true { out[e.key] = e }
        return out
    }

    /// What to publish (keys changed here since the last publish) and what to take over from other
    /// Macs (keys they changed more recently). `published` is updated.
    public static func sync(local: [String: String], published: inout [String: String], merged: [String: SharedEntry],
                            me: String, clock: HybridClock) -> (publish: [SharedEntry], apply: [String: String?]) {
        for e in merged.values { clock.observe(e.at) }
        var publish: [SharedEntry] = []
        var apply: [String: String?] = [:]
        for key in Set(local.keys).union(published.keys) {
            let value = local[key]
            if value != published[key] {
                publish.append(SharedEntry(key: key, value: value, at: clock.now()))
                published[key] = value
            } else if let w = merged[key], w.at.mac != me, w.value != value {
                apply[key] = w.value
                published[key] = w.value
            }
        }
        for (key, w) in merged where local[key] == nil && published[key] == nil && w.at.mac != me && w.value != nil {
            apply[key] = w.value
            published[key] = w.value
        }
        return (publish, apply)
    }
}

// MARK: Owners and requests

/// Each folder and drive has one owner Mac: only it moves, renames or backs up there. Other Macs
/// view, search and approve; their approvals become requests the owner carries out.
public enum FolderOwners {
    public static let prefix = "owner:"

    /// Longest matching folder wins; nil when nobody claimed it (then any Mac may act, as before).
    public static func owner(of path: String, owners: [String: String]) -> String? {
        owners.filter { path == $0.key || path.hasPrefix($0.key + "/") }.max { $0.key.count < $1.key.count }?.value
    }

    public static func owners(_ merged: [String: SharedEntry]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, e) in merged where k.hasPrefix(prefix) {
            if let v = e.value, let mac = try? JSONDecoder().decode(String.self, from: Data(v.utf8)) { out[String(k.dropFirst(prefix.count))] = mac }
        }
        return out
    }

    public static func canChange(_ path: String, me: String, owners: [String: String]) -> Bool {
        (owner(of: path, owners: owners) ?? me) == me
    }

    /// The home Mac owns the library, drives, iCloud Drive and synced Desktop & Documents; a companion its own folders.
    public static func defaults(me: String, role: MacRole?, library: String?, drives: [String], home: String, ownFolders: [String]) -> [String: String] {
        defaults(me: me, role: role, libraries: library.map { [$0] } ?? [], drives: drives, home: home, ownFolders: ownFolders)
    }

    /// `libraries`: the library's bases (Documents, Photos, Videos), wherever each is.
    public static func defaults(me: String, role: MacRole?, libraries: [String], drives: [String], home: String, ownFolders: [String]) -> [String: String] {
        var out: [String: String] = [:]
        switch role {
        case .home?:
            for p in libraries + drives + [home + "/Library/Mobile Documents"] { out[p] = me }
        case .companion?:
            for p in ownFolders where !libraries.contains(where: { p.hasPrefix($0) }) && !p.hasPrefix(home + "/Library/Mobile Documents") { out[p] = me }
        case nil:
            break
        }
        return out
    }

    /// Entries that hand every folder of `retired` to `me` (after the user confirms "Take over").
    public static func takeOver(_ retired: String, me: String, owners: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (folder, mac) in owners where mac == retired { out[prefix + folder] = SharedJSON.string(me) }
        return out
    }
}

public struct ChangeRequest: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case waiting, done, failed, declined }
    public let id: String
    public let from: String
    public let fromName: String
    public let owner: String
    public let label: String
    public let moves: [Move]
    public let at: Date
    public struct Move: Codable, Equatable, Sendable { public let from: String; public let to: String }
    public init(id: String = UUID().uuidString, from: String, fromName: String, owner: String, label: String, moves: [Move], at: Date = Date()) {
        self.id = id; self.from = from; self.fromName = fromName; self.owner = owner; self.label = label; self.moves = moves; self.at = at
    }
}

public enum ChangeRequests {
    public static let prefix = "request:", statusPrefix = "requestStatus:"

    public static func all(_ merged: [String: SharedEntry]) -> [(ChangeRequest, ChangeRequest.Status)] {
        merged.compactMap { k, e -> (ChangeRequest, ChangeRequest.Status)? in
            guard k.hasPrefix(prefix), let v = e.value, let r = try? JSONDecoder.iso.decode(ChangeRequest.self, from: Data(v.utf8)) else { return nil }
            let s = merged[statusPrefix + r.id]?.value.flatMap { try? JSONDecoder().decode(ChangeRequest.Status.self, from: Data($0.utf8)) } ?? .waiting
            return (r, s)
        }.sorted { $0.0.at > $1.0.at }
    }

    /// Requests this Mac should carry out.
    public static func waiting(for me: String, _ merged: [String: SharedEntry]) -> [ChangeRequest] {
        all(merged).filter { $0.0.owner == me && $0.1 == .waiting }.map(\.0)
    }

    /// Splits planned moves: those this Mac may make, and one request per owning Mac for the rest.
    public static func split(_ moves: [PlannedMove], me: String, myName: String, owners: [String: String], label: String)
        -> (mine: [PlannedMove], requests: [ChangeRequest]) {
        var mine: [PlannedMove] = []
        var byOwner: [String: [ChangeRequest.Move]] = [:]
        for m in moves {
            let o = FolderOwners.owner(of: m.from, owners: owners) ?? FolderOwners.owner(of: m.to, owners: owners) ?? me
            let o2 = FolderOwners.owner(of: m.to, owners: owners) ?? o
            if o == me && o2 == me { mine.append(m) } else { byOwner[o == me ? o2 : o, default: []].append(.init(from: m.from, to: m.to)) }
        }
        let requests = byOwner.map { ChangeRequest(from: me, fromName: myName, owner: $0.key, label: label, moves: $0.value) }
        return (mine, requests)
    }
}

public enum SharedJSON {
    public static func string<T: Encodable>(_ v: T) -> String {
        String(decoding: (try? JSONEncoder.iso.encode(v)) ?? Data("null".utf8), as: UTF8.self)
    }
}

extension JSONEncoder {
    public static var iso: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .sortedKeys; return e }
}
extension JSONDecoder {
    public static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

/// What a Mac tells the others about itself: name, role, last protection check.
public struct MacStatus: Codable, Equatable, Sendable {
    public var name: String
    public var role: MacRole?
    public var protectionCheckedAt: Date?
    public var filesShort: Int
    public var seen: Date
    public init(name: String, role: MacRole?, protectionCheckedAt: Date?, filesShort: Int, seen: Date) {
        self.name = name; self.role = role; self.protectionCheckedAt = protectionCheckedAt; self.filesShort = filesShort; self.seen = seen
    }
    public static let prefix = "mac:"

    public static func all(_ merged: [String: SharedEntry]) -> [String: MacStatus] {
        var out: [String: MacStatus] = [:]
        for (k, e) in merged where k.hasPrefix(prefix) {
            if let v = e.value, let s = try? JSONDecoder.iso.decode(MacStatus.self, from: Data(v.utf8)) { out[String(k.dropFirst(prefix.count))] = s }
        }
        return out
    }

    /// The companion's Today line about the home Mac.
    public static func homeLine(_ macs: [String: MacStatus], me: String, notSentHome: Int, now: Date = Date()) -> String? {
        guard let home = macs.first(where: { $0.key != me && $0.value.role == .home })?.value else { return nil }
        if notSentHome > 0 { return "\(notSentHome.formatted()) file\(notSentHome == 1 ? " is" : "s are") on this Mac only, not sent home to \(home.name) yet." }
        guard let at = home.protectionCheckedAt else { return "\(home.name) has not checked its backups yet." }
        let hours = max(0, Int(now.timeIntervalSince(at) / 3600))
        let ago = hours == 0 ? "less than an hour ago" : "\(hours) hour\(hours == 1 ? "" : "s") ago"
        return home.filesShort == 0 ? "Last checked on \(home.name) \(ago): all files have two copies."
                                    : "Last checked on \(home.name) \(ago): \(home.filesShort.formatted()) files have one copy."
    }
}
