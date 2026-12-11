import AppKit
import CryptoKit
import OrganizerCore
import Security

/// The family key in the Keychain (this Mac only, never synced by Hearthbox).
enum FamilyKeychain {
    static let service = "Hearthbox family key"

    static func save(_ key: SymmetricKey, epoch: Int) {
        let data = key.withUnsafeBytes { (p: UnsafeRawBufferPointer) in Data(p) }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "epoch-\(epoch)"]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(epoch: Int) -> SymmetricKey? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "epoch-\(epoch)", kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return SymmetricKey(data: d)
    }
}

extension AppModel {
    var sharedFolder: SharedFolder? {
        guard let icloud = Heartbeat.iCloudFolder() else { return nil }
        return SharedFolder(root: URL(fileURLWithPath: icloud), mac: MacID.current())
    }

    var sharedSupport: URL { LibraryConfig.supportDirectory }

    /// Keys this Mac last published (or took over), and its own requests and claims.
    var sharedPublished: [String: String] {
        get { (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: sharedSupport.appendingPathComponent("shared-published.json")))) ?? [:] }
        set { try? JSONEncoder().encode(newValue).write(to: sharedSupport.appendingPathComponent("shared-published.json")) }
    }
    var sharedExtra: [String: String] {
        get { (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: sharedSupport.appendingPathComponent("shared-extra.json")))) ?? [:] }
        set { try? JSONEncoder().encode(newValue).write(to: sharedSupport.appendingPathComponent("shared-extra.json")) }
    }

    /// Turns sharing on with the family passphrase (the first Mac sets it; the others must match).
    func startSharing(passphrase: String) -> String? {
        guard let folder = sharedFolder else { return "iCloud Drive is not on for this Mac." }
        do {
            guard let (epoch, salt) = try folder.salt() else { return "Could not reach iCloud Drive." }
            let key = FamilyKey.derive(passphrase: passphrase, salt: salt, epoch: epoch)
            try folder.verify(key, epoch: epoch)
            FamilyKeychain.save(key, epoch: epoch)
            config.homeMac.sharing = true
            config.homeMac.sharingEpoch = epoch
            saveConfig()
            sharedProblem = nil
            syncShared()
            return nil
        } catch SharedStateError.wrongPassphrase {
            return "That is not the passphrase your other Mac uses."
        } catch {
            return error.localizedDescription
        }
    }

    func stopSharing() {
        config.homeMac.sharing = false
        saveConfig()
        sharedMerged = [:]
    }

    /// New passphrase: this Mac's entries are re-encrypted; the other Macs ask for the new one.
    func rotatePassphrase(_ passphrase: String) -> String? {
        guard let folder = sharedFolder, let old = FamilyKeychain.load(epoch: config.homeMac.sharingEpoch) else { return "Sharing is not set up." }
        do {
            let (key, epoch) = try folder.rotate(oldKey: old, oldEpoch: config.homeMac.sharingEpoch, passphrase: passphrase)
            FamilyKeychain.save(key, epoch: epoch)
            config.homeMac.sharingEpoch = epoch
            saveConfig()
            syncShared()
            return nil
        } catch { return error.localizedDescription }
    }

    /// What this Mac shares: rules, topics, family profiles, its owners, History, pool drives, status.
    func sharedLocalSnapshot() -> [String: String] {
        let me = MacID.current()
        var out = sharedExtra
        out["rules"] = SharedJSON.string(config.inboxRules)
        out["topics"] = SharedJSON.string(config.topics)
        for p in profiles {
            var q = p; q.id = 0
            out["profile:" + p.name.lowercased()] = SharedJSON.string(q)
        }
        let drives = poolMembers.map(\.mountPath).filter { !$0.isEmpty }
        for (folder, mac) in FolderOwners.defaults(me: me, role: config.homeMac.role, libraries: config.libraryRoots, drives: drives,
                                                   home: homePath, ownFolders: config.folders.map(\.path)) {
            out[FolderOwners.prefix + folder] = SharedJSON.string(mac)
        }
        for b in ((try? FileMover(index: index).recentBatches(limit: 30)) ?? []) {
            out["history:\(me):\(b.batch)"] = SharedJSON.string(["label": b.label, "mac": libraryName])
        }
        for m in poolMembers { out["poolDrive:" + m.driveID] = SharedJSON.string(["name": m.name, "mac": me]) }
        let short = protection?.oneCopy ?? 0
        out[MacStatus.prefix + me] = SharedJSON.string(MacStatus(name: libraryName, role: config.homeMac.role,
                                                                  protectionCheckedAt: protection == nil ? nil : Date(), filesShort: short, seen: Date()))
        return out
    }

    /// One round: read every Mac's log, publish what changed here, take over newer shared values,
    /// carry out requests addressed to this Mac.
    func syncShared() {
        guard config.homeMac.sharing, let folder = sharedFolder else { return }
        let epoch = config.homeMac.sharingEpoch
        if folder.latestEpoch > epoch {
            sharedProblem = "The family passphrase was changed on another Mac. Enter the new one to keep sharing."
            return
        }
        guard let key = FamilyKeychain.load(epoch: epoch) else { sharedProblem = "Enter the family passphrase to share with your other Macs."; return }
        let local = sharedLocalSnapshot()
        var published = sharedPublished
        let clock = sharedClock, me = MacID.current()
        Task.detached(priority: .utility) {
            let read = folder.readAll(key: key, epoch: epoch)
            let merged = SharedMerge.latest(read.entries)
            let r = SharedMerge.sync(local: local, published: &published, merged: merged, me: me, clock: clock)
            try? folder.append(r.publish, key: key, epoch: epoch)
            let after = SharedMerge.latest(folder.readAll(key: key, epoch: epoch).entries)
            let final = published
            await MainActor.run {
                self.sharedPublished = final
                self.sharedMerged = after
                self.sharedProblem = read.unreadable > 0 ? "\(read.unreadable) shared entries could not be read (another passphrase?)." : nil
                self.applyShared(r.apply)
                self.carryOutRequests()
            }
        }
    }

    func applyShared(_ apply: [String: String?]) {
        var changed = false
        for (key, value) in apply {
            guard let value, let data = value.data(using: .utf8) else { continue }
            if key == "rules", let rules = try? JSONDecoder.iso.decode([InboxRule].self, from: data) { config.inboxRules = rules; changed = true }
            else if key == "topics", let topics = try? JSONDecoder.iso.decode([String].self, from: data) { config.topics = topics; changed = true }
            else if key.hasPrefix("profile:"), var p = try? JSONDecoder.iso.decode(FamilyProfile.self, from: data) {
                p.id = profiles.first { $0.name.lowercased() == p.name.lowercased() }?.id ?? 0
                _ = try? index.saveProfile(p)
                profiles = (try? index.profiles()) ?? profiles
            }
        }
        if changed { saveConfig() }
    }

    var sharedOwners: [String: String] { FolderOwners.owners(sharedMerged) }
    var otherMacStatuses: [String: MacStatus] { MacStatus.all(sharedMerged).filter { $0.key != MacID.current() } }

    func macName(_ id: String) -> String { MacStatus.all(sharedMerged)[id]?.name ?? "another Mac" }

    /// With sharing on, moves in folders another Mac owns become requests to it.
    func splitByOwner(_ moves: [PlannedMove], label: String) -> [PlannedMove] {
        guard config.homeMac.sharing, !sharedMerged.isEmpty else { return moves }
        let split = ChangeRequests.split(moves, me: MacID.current(), myName: libraryName, owners: sharedOwners, label: label)
        guard !split.requests.isEmpty else { return moves }
        var extra = sharedExtra
        for r in split.requests { extra[ChangeRequests.prefix + r.id] = SharedJSON.string(r) }
        sharedExtra = extra
        let names = Set(split.requests.map { macName($0.owner) }).sorted().joined(separator: ", ")
        lastMessage = "\(split.requests.reduce(0) { $0 + $1.moves.count }) changes are in folders \(names) looks after: sent there to carry out. Safety & Setup > One library shows their status."
        syncShared()
        return split.mine
    }

    /// The owner carries out what other Macs asked for (each as one History batch).
    func carryOutRequests() {
        let waiting = ChangeRequests.waiting(for: MacID.current(), sharedMerged)
        guard !waiting.isEmpty, activity == nil else { return }
        let index = self.index
        Task.detached(priority: .utility) {
            var statuses: [String: ChangeRequest.Status] = [:]
            for r in waiting {
                let moves = r.moves.map { PlannedMove(from: $0.from, to: $0.to) }
                let rep = try? FileMover(index: index).apply(moves, label: "\(r.label) (asked on \(r.fromName))")
                statuses[r.id] = rep == nil ? .failed : (rep!.moved > 0 || moves.isEmpty ? .done : .failed)
            }
            let done = statuses
            await MainActor.run {
                var extra = self.sharedExtra
                for (id, s) in done { extra[ChangeRequests.statusPrefix + id] = SharedJSON.string(s) }
                self.sharedExtra = extra
                self.reloadFromIndex()
                self.syncShared()
            }
        }
    }

    /// After the user confirms: every folder of `retired` is looked after by this Mac.
    func takeOver(_ retired: String) {
        var extra = sharedExtra
        for (k, v) in FolderOwners.takeOver(retired, me: MacID.current(), owners: sharedOwners) { extra[k] = v }
        sharedExtra = extra
        syncShared()
    }

    /// Pool drives of another Mac that are plugged in here: Hearthbox does not write to them unless asked.
    func findForeignPoolDrives() {
        let me = MacID.current(), mine = Set(poolMembers.map(\.driveID))
        foreignPoolDrives = SystemVolumeProbe().mounted().compactMap { v in
            guard !mine.contains(v.volumeUUID), let owner = PoolStore.ownerMac(mountPath: v.mountPath), owner != me else { return nil }
            return (v, owner)
        }
    }

    /// For a companion's Today: about the home Mac.
    var homeMacLine: String? {
        guard config.homeMac.sharing, config.homeMac.role == .companion else { return nil }
        let sent = (try? HomeInbox.sent(index: index)) ?? []
        let local = (photos + documents).filter { !$0.sha256.isEmpty && !$0.inCloud }
        let notSent = config.homeMac.inboxPath == nil ? 0 : local.filter { !sent.contains($0.sha256) }.count
        return MacStatus.homeLine(MacStatus.all(sharedMerged), me: MacID.current(), notSentHome: notSent)
    }
}
