import SwiftUI
import OrganizerCore

/// One library: measure what is where, copy one best copy of everything into the library drive by
/// drive, and clear old folders only once their files have two checked copies.
struct OneLibraryView: View {
    @EnvironmentObject var model: AppModel
    @State private var pending: PendingCopy?
    @State private var chosen = Set<String>()

    struct PendingCopy: Identifiable {
        let id = UUID()
        let title: String
        let plan: [OneLibrary.PlannedCopy]
        let preview: LibraryBases.Preview
    }

    @State private var preparing = false

    private func prepare(_ title: @escaping (Int) -> String, only: String? = nil) {
        guard !preparing else { return }
        preparing = true
        Task {
            let r = await model.libraryCopyPlan(only: only)
            preparing = false
            var t = title(r.plan.count)
            if r.preview.sameDriveFiles > 0, t.hasPrefix("Copy ") { t = "Organize " + t.dropFirst(5) }
            pending = PendingCopy(title: t, plan: r.plan, preview: r.preview)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Gather one best copy of every photo and document into one library, keep a second copy in the backup pool, then clear the old copies. Hearthbox only copies; nothing leaves its place until you clear it, and cleared files wait in Review for 30 days.")
                    .foregroundStyle(.secondary)
                if model.otherMacs.isEmpty == false { otherMacsBanner }
                if !model.config.hasLibrary {
                    chooseLibrary
                } else {
                    LibraryBasesSection()
                    measureSection
                    wizard
                    safeToClearSection
                }
                TwoMacsSection()
                SharedMacsSection()
            }
            .padding(24)
            .frame(maxWidth: 860, alignment: .leading)
        }
        .navigationTitle("One library")
        .onAppear { model.measureOneLibrary(); model.refreshProtection() }
        .confirmationDialog(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { p in
            let moving = p.preview.sameDriveFiles > 0
            Button("\(moving ? "Organize" : "Copy") \(p.plan.count.formatted()) Files") { model.copyToLibrary(p.plan) }
                .disabled((p.preview.blocked && !moving) || p.preview.sameDriveTooFull)
            Button("Cancel", role: .cancel) {}
        } message: { p in
            Text((p.preview.lines + [
                p.preview.sameDriveFiles > 0 ? "Files on the same drive are moved into the library (no extra space); the others are copied and checked, their originals stay where they are." : "Each copy is checked; the originals stay where they are.",
                p.preview.blocked ? "Files that don't fit stay where they are." : "",
                "History can undo it.",
            ].filter { !$0.isEmpty }).joined(separator: "\n"))
        }
    }

    private func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    private func size(of path: String) -> Int64 { Int64((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)??.int64Value ?? 0) }

    private var otherMacsBanner: some View {
        Label("\(model.otherMacs.map(\.name).joined(separator: ", ")) is working on these folders now, so automatic rules only suggest until it is done.",
              systemImage: "laptopcomputer.and.arrow.down")
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }

    private var chooseLibrary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("1. Choose where the library lives").font(.headline)
            Text("Documents, photos and videos each get a folder: documents by person and topic (in ~/Documents they sync through iCloud), photos and videos by year and event, best on a drive that stays connected to the Mac at home.")
                .foregroundStyle(.secondary)
            Form { LibraryBaseRows() }.formStyle(.grouped).frame(maxWidth: 760)
            Button("Or Use One Folder for Everything…") { model.chooseLibraryFolder() }.buttonStyle(.link)
        }
    }

    // MARK: Measure

    @ViewBuilder private var measureSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("What you have").font(.headline)
                Spacer()
                if model.measuring { ProgressView().controlSize(.small) }
                Button("Measure Again") { model.measureOneLibrary() }.disabled(model.measuring)
            }
            if let m = model.oneLibraryMeasure {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        Text("Place").bold(); Text("Files").bold(); Text("Size").bold()
                        Text("Only here").bold(); Text("Also elsewhere").bold()
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(m.places) { p in
                        GridRow {
                            Label(p.place.name, systemImage: icon(p.place.kind))
                            Text(p.files.formatted()).monospacedDigit()
                            Text(bytes(p.bytes)).monospacedDigit()
                            Text(bytes(p.uniqueBytes)).monospacedDigit()
                            Text(bytes(p.copyBytes)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Counted once, you have \(m.uniqueFiles.formatted()) different files, \(bytes(m.uniqueBytes)). \(m.toCopyFiles.formatted()) of them (\(bytes(m.toCopyBytes))) are not in the library yet.")
                capacity(m)
            } else {
                Text("Measuring…").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func capacity(_ m: OneLibrary.Measure) -> some View {
        if m.libraryShortBytes > 0 {
            Label("The library's disk has \(bytes(m.libraryFree)) free: \(bytes(m.libraryShortBytes)) short. Free up space or choose a bigger drive for the library.",
                  systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else {
            Label("The library's disk has room (\(bytes(m.libraryFree)) free).", systemImage: "checkmark.circle").foregroundStyle(.green)
        }
        if model.config.backupsMigrated {
            Label(model.config.backupTargets.isEmpty ? "No backup yet: choose a drive for Backup 1 under Backup."
                  : "Backups: " + model.config.backupTargets.map(\.name).joined(separator: " and ") + ". Old copies can be cleared once the library and both backups have them.",
                  systemImage: model.config.backupTargets.isEmpty ? "externaldrive.badge.plus" : "externaldrive.badge.checkmark")
                .foregroundStyle(model.config.backupTargets.isEmpty ? .orange : .secondary)
        } else if model.poolMembers.isEmpty {
            Label("No backup pool yet: add a drive under Protection so everything gets its second copy (needs about \(bytes(m.uniqueBytes))).",
                  systemImage: "externaldrive.badge.plus").foregroundStyle(.orange)
        } else if m.poolShortBytes > 0 {
            Label("The backup pool holds about \(bytes(m.poolUsable)): \(bytes(m.poolShortBytes)) short of a second copy of everything. Add a drive under Protection.",
                  systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else {
            Label("The backup pool has room for a second copy of everything.", systemImage: "checkmark.circle").foregroundStyle(.green)
        }
    }

    private func icon(_ k: OneLibrary.Place.Kind) -> String {
        switch k {
        case .library: "square.stack.3d.up"
        case .mac: "desktopcomputer"
        case .iCloud: "icloud"
        case .drive: "externaldrive"
        }
    }

    // MARK: Drive by drive

    @ViewBuilder private var wizard: some View {
        if let m = model.oneLibraryMeasure {
            let places = m.places.filter { $0.place.kind != .library }
            VStack(alignment: .leading, spacing: 10) {
                Text("Drive by drive").font(.headline)
                Text("Plug in one old drive at a time. For each: add what the library is missing (moved if it is already on the library's drive, copied otherwise), let the pool make its second copy, then clear it.")
                    .foregroundStyle(.secondary)
                ForEach(places) { p in placeRow(p) }
                if m.toCopyFiles > 0 {
                    Button("Add Everything Missing (\(m.toCopyFiles.formatted()) files)…") {
                        prepare { n in "Copy \(n.formatted()) files to the library?" }
                    }
                    .disabled(model.activity != nil || preparing)
                }
            }
        }
    }

    private func placeRow(_ p: OneLibrary.PlaceMeasure) -> some View {
        let clear = model.safeToClear.filter { OneLibrary.place(of: $0.folder, libraryRoots: model.config.libraryRoots, home: model.homePath).key == p.place.key }
        let plugged = p.place.kind != .drive || FileManager.default.fileExists(atPath: "/Volumes/" + p.place.name)
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon(p.place.kind)).font(.title2).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(p.place.name).bold()
                step(1, done: p.toCopyFiles == 0,
                     p.toCopyFiles == 0 ? "Everything here is in the library" : "\(p.toCopyFiles.formatted()) files (\(bytes(p.toCopyBytes))) to copy to the library")
                if model.config.backupsMigrated {
                    step(2, done: false, model.config.backupTargets.isEmpty ? "Backups: choose a drive for Backup 1 under Backup" : "Backed up by Backup 1 and 2")
                } else {
                    step(2, done: p.toCopyFiles == 0 && !model.poolMembers.isEmpty && (model.poolStatus?.waitingFiles ?? 0) == 0,
                         model.poolMembers.isEmpty ? "Second copy: add a pool drive under Protection" : "Second copy in the backup pool")
                }
                step(3, done: false, clear.isEmpty ? "Safe to clear: not yet" : "Safe to clear: \(clear.count) folder\(clear.count == 1 ? "" : "s"), \(bytes(clear.reduce(0) { $0 + $1.bytes }))")
                if !plugged { Text("Not plugged in").font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if p.toCopyFiles > 0 {
                Button("Add to Library…") {
                    let name = p.place.name
                    prepare({ n in "Copy \(n.formatted()) files from \(name)?" }, only: p.place.key)
                }
                .disabled(!plugged || model.activity != nil || preparing)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
    }

    private func step(_ n: Int, done: Bool, _ text: String) -> some View {
        Label(text, systemImage: done ? "checkmark.circle.fill" : "\(n).circle")
            .foregroundStyle(done ? Color.green : Color.primary)
            .font(.callout)
    }

    // MARK: Safe to clear

    @ViewBuilder private var safeToClearSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Safe to clear").font(.headline)
            if model.adoptedCopyCount > 0 {
                Text("\(model.adoptedCopyCount.formatted()) files already on your backup drives match the library and count as its backup copies, so they aren't copied again. Their folders are kept.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if model.safeToClear.isEmpty {
                Text(model.config.backupsMigrated ? "Folders appear here when every file in them is in the library and has a checked copy on both Backup 1 and Backup 2 (three copies)."
                                                  : "Folders appear here when every file in them is in the library and has a checked copy in the backup pool.")
                    .foregroundStyle(.secondary)
            } else {
                Text((model.config.backupsMigrated ? "Every file in these folders is in the library and on both backups." : "Every file in these folders is in the library and in the backup pool.") + " Moving them to Review frees the space; they stay in Review for 30 days.")
                    .foregroundStyle(.secondary)
                ForEach(model.safeToClear) { c in
                    Toggle(isOn: Binding(get: { chosen.contains(c.folder) }, set: { if $0 { chosen.insert(c.folder) } else { chosen.remove(c.folder) } })) {
                        HStack {
                            Text(c.folder).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text("\(c.files.count.formatted()) files, \(bytes(c.bytes))").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                Button("Move \(chosen.count) Folder\(chosen.count == 1 ? "" : "s") to Review…") {
                    model.clearToReview(model.safeToClear.filter { chosen.contains($0.folder) })
                    chosen = []
                }
                .disabled(chosen.isEmpty || model.activity != nil)
            }
        }
    }
}

/// Home Mac or companion: a MacBook sends new photos and documents to the home Mac's shared Inbox.
struct TwoMacsSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Two Macs").font(.headline)
            Picker("This Mac is", selection: Binding(get: { model.config.homeMac.role }, set: { model.setMacRole($0) })) {
                Text("My only Mac").tag(MacRole?.none)
                Text("The home Mac (keeps the library)").tag(MacRole?.some(.home))
                Text("A companion (sends new files home)").tag(MacRole?.some(.companion))
            }
            .pickerStyle(.radioGroup)
            switch model.config.homeMac.role {
            case .home?: home
            case .companion?: companion
            case nil: EmptyView()
            }
        }
    }

    private var inboxLine: some View {
        HStack {
            if let p = model.config.homeMac.inboxPath {
                Label(p, systemImage: model.reachableInbox == nil ? "externaldrive.badge.xmark" : "tray.and.arrow.down")
                    .foregroundStyle(model.reachableInbox == nil ? Color.orange : Color.primary)
                    .lineLimit(1).truncationMode(.middle)
                if model.reachableInbox == nil { Text("not connected").foregroundStyle(.orange) }
            }
            Button(model.config.homeMac.inboxPath == nil ? "Choose Inbox…" : "Change…") { model.chooseInbox() }
        }
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("1. Choose (or create) an Inbox folder here. What arrives in it is filed by your Automations rules.")
            inboxLine
            Text("2. Share it: open File Sharing, turn it on, click + under Shared Folders and add the Inbox. Hearthbox does not change sharing for you.")
            Button("Open File Sharing Settings") { model.openFileSharingSettings() }
            Text("3. On the MacBook, choose \"A companion\" and pick this Inbox from Finder's Network section.")
        }
        .font(.callout)
    }

    private var companion: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Connect to the home Mac in Finder (Network), then choose its shared Inbox. New photos, videos and documents are copied there about once an hour while it is connected, each checked; they stay on this Mac too.")
                .font(.callout).foregroundStyle(.secondary)
            inboxLine
            Button("Send New Files Now") { model.sendHomeNow() }
                .disabled(model.reachableInbox == nil || model.activity != nil)
            Toggle("Keep only the last 12 months on this Mac", isOn: .constant(false))
                .disabled(true)
            Text("Coming later: older files will be removed from this Mac only once the home Mac confirms they are in its library with a second copy in its pool.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// "Share with my other Macs": the family passphrase, the other Macs, who looks after which
/// folder, requests between Macs, and Take Over for a retired Mac.
struct SharedMacsSection: View {
    @EnvironmentObject var model: AppModel
    @State private var asking = false
    @State private var rotating = false
    @State private var retire: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Share with my other Macs").font(.headline)
            Text("Macs signed in to the same Apple Account share family profiles, rules, topics, History, pool drives and protection through iCloud Drive, encrypted with a family passphrase. Indexes and files are not shared. Each folder is looked after by one Mac; changes another Mac approves there are sent to it as requests.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Share with my other Macs", isOn: Binding(get: { model.config.homeMac.sharing }, set: { on in
                if on { asking = true } else { model.stopSharing() }
            }))
            if let p = model.sharedProblem {
                HStack {
                    Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button("Enter Passphrase…") { asking = true }
                }
            }
            if model.config.homeMac.sharing {
                macs
                owners
                requests
                Button("Change Family Passphrase…") { rotating = true }
            }
        }
        .sheet(isPresented: $asking) {
            PassphraseSheet(title: "Family passphrase", note: "Use the same passphrase on each Mac. It never leaves this Mac; only a key made from it is kept, in the Keychain.") { pass in
                model.startSharing(passphrase: pass)
            }
        }
        .sheet(isPresented: $rotating) {
            PassphraseSheet(title: "New family passphrase", note: "Your other Macs will ask for the new passphrase.") { pass in
                model.rotatePassphrase(pass)
            }
        }
        .confirmationDialog("Take over from \(retire.map { model.macName($0) } ?? "")?", isPresented: Binding(get: { retire != nil }, set: { if !$0 { retire = nil } }),
                            titleVisibility: .visible, presenting: retire) { mac in
            Button("Take Over") { model.takeOver(mac) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This Mac will look after every folder and drive the other Mac looked after. Do this only when that Mac is retired or gone.")
        }
    }

    private var macs: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(model.otherMacStatuses.sorted { $0.value.name < $1.value.name }, id: \.key) { id, s in
                HStack {
                    Image(systemName: s.role == .home ? "desktopcomputer" : "laptopcomputer")
                    Text(s.name).bold()
                    Text("seen \(s.seen.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary)
                    Spacer()
                    Button("Take Over…") { retire = id }
                }
            }
            if model.otherMacStatuses.isEmpty { Text("No other Mac has joined yet.").foregroundStyle(.secondary) }
        }
    }

    private var owners: some View {
        DisclosureGroup("Who looks after which folder") {
            ForEach(model.sharedOwners.sorted { $0.key < $1.key }, id: \.key) { folder, mac in
                HStack {
                    Text(folder).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(mac == MacID.current() ? "This Mac" : model.macName(mac)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var requests: some View {
        let all = ChangeRequests.all(model.sharedMerged)
        return DisclosureGroup("Requests between Macs (\(all.filter { $0.1 == .waiting }.count) waiting)") {
            ForEach(all, id: \.0.id) { r, status in
                HStack {
                    Text(r.label)
                    Text("from \(r.fromName) to \(model.macName(r.owner))").foregroundStyle(.secondary)
                    Spacer()
                    Text(status.rawValue.capitalized).foregroundStyle(status == .done ? .green : status == .waiting ? .orange : .red)
                }
            }
        }
    }
}

struct PassphraseSheet: View {
    let title: String
    let note: String
    let submit: (String) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var first = ""
    @State private var second = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(note).font(.callout).foregroundStyle(.secondary)
            SecureField("Passphrase", text: $first)
            SecureField("Again", text: $second)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("OK") {
                    guard first.count >= 8 else { error = "Use at least 8 characters (a few words is best)."; return }
                    guard first == second else { error = "The two don't match."; return }
                    if let e = submit(first) { error = e } else { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
