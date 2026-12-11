import SwiftUI
import OrganizerCore

/// Free iCloud space: archive first (library + backup pool), remove only with two checked copies.
struct ICloudSpaceView: View {
    @EnvironmentObject var model: AppModel
    @State private var ticked: Set<ReliefCategory> = Set(ReliefCategory.allCases.filter(\.onByDefault))
    @State private var open: Set<ReliefCategory> = []
    @State private var confirmArchive: [ReliefItem]?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Hearthbox finds what can leave iCloud, archives the originals into your library (the backup pool makes the second copy), and only then removes them from iCloud. Your iCloud plan's total isn't readable by apps; the sizes below are from Photos and iCloud Drive.")
                    .foregroundStyle(.secondary)
                if ApplePhotosLibrary.access == .notAsked {
                    HStack {
                        Text("Hearthbox needs to see your Photos library to find what can leave iCloud.")
                        Button("Allow Access to Photos") { Task { _ = await ApplePhotosLibrary.requestAccess(); model.refreshRelief(analyze: true) } }
                    }
                } else if !model.photosAccessOK {
                    HStack {
                        Text("macOS didn't give Hearthbox access to Photos.")
                        Button("Open Privacy Settings") { NSWorkspace.shared.open(ApplePhotosLibrary.privacySettingsURL) }
                    }
                }
                if model.config.photoLibraryRoot == nil {
                    Label("Choose where your library keeps photos and videos first (One library), so archived items have a home.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if let s = model.reliefStatus { HStack { ProgressView().controlSize(.small); Text(s).foregroundStyle(.secondary) } }
                summary
                ForEach(ReliefCategory.allCases) { c in category(c) }
                actions
                settings
                cantSee
            }
            .padding(24)
            .frame(maxWidth: 860, alignment: .leading)
        }
        .navigationTitle("iCloud space")
        .onAppear { model.refreshRelief(analyze: true); model.refreshProtection() }
        .onDisappear { model.reliefTask?.cancel(); model.reliefStatus = nil }
        .confirmationDialog("Archive \(confirmArchive?.count ?? 0) items to your library?", isPresented: Binding(get: { confirmArchive != nil }, set: { if !$0 { confirmArchive = nil } }),
                            titleVisibility: .visible, presenting: confirmArchive) { items in
            Button("Archive (\(bytes(ICloudRelief.total(items))))") { model.archiveRelief(items, alsoPDF: items.contains { $0.category == .receipts }) }
            Button("Cancel", role: .cancel) {}
        } message: { items in
            Text("Originals (with Live Photo videos and edits) are downloaded from iCloud as needed and saved under \u{201C}\(ICloudRelief.archiveFolder)\u{201D} in your library, \(bytes(ICloudRelief.total(items))) in all. Nothing is removed from Photos now.")
        }
    }

    private func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    private var chosen: [ReliefItem] { ticked.flatMap { model.reliefItems[$0] ?? [] } }

    private var summary: some View {
        let all = chosen
        let archived = all.filter { model.reliefArchived[$0.id] != nil || $0.isDriveFile }
        let ready = all.filter { model.reliefRemovable.contains($0.id) || $0.isDriveFile }
        return VStack(alignment: .leading, spacing: 4) {
            Text("Ticked: \(all.count.formatted()) items, \(bytes(ICloudRelief.total(all)))").font(.title3.bold())
            Text("Archived: \(archived.count.formatted()) · Two copies, ready to remove: \(ready.count.formatted()) (\(bytes(ICloudRelief.total(ready))))")
                .foregroundStyle(.secondary)
        }
    }

    private func category(_ c: ReliefCategory) -> some View {
        let items = model.reliefItems[c] ?? []
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Toggle(isOn: Binding(get: { ticked.contains(c) }, set: { if $0 { ticked.insert(c) } else { ticked.remove(c) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.title).bold()
                        Text(c.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(items.isEmpty)
                Spacer()
                Text("\(items.count.formatted()) · \(bytes(ICloudRelief.total(items)))").monospacedDigit().foregroundStyle(.secondary)
                Button(open.contains(c) ? "Hide" : "Show") { if open.contains(c) { open.remove(c) } else { open.insert(c) } }
                    .disabled(items.isEmpty)
            }
            if c.reviewOnly { Text("Look through these first: not ticked for you.").font(.caption).foregroundStyle(.orange) }
            if open.contains(c) { itemGrid(items) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
    }

    private func itemGrid(_ items: [ReliefItem]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
            ForEach(Array(items.prefix(120))) { item in
                VStack(alignment: .leading, spacing: 2) {
                    if item.isDriveFile {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: item.id)).resizable().frame(width: 64, height: 64)
                        Text(item.name).font(.caption).lineLimit(1)
                    } else if let a = model.reliefAssetsByID[item.id] {
                        ApplePhotoThumbnail(asset: ApplePhotoAsset(id: a.id, created: a.created, isVideo: a.isVideo), size: 110)
                            .onTapGesture(count: 2) { ApplePhotosLibrary.openInPhotos(a.id) }
                    }
                    Text(item.reason).font(.caption2).lineLimit(2)
                    HStack(spacing: 4) {
                        Text(bytes(item.size)).font(.caption2).foregroundStyle(.secondary)
                        if model.reliefRemovable.contains(item.id) { Image(systemName: "checkmark.shield.fill").foregroundStyle(.green).font(.caption2).help("Two checked copies") }
                        else if model.reliefArchived[item.id] != nil { Image(systemName: "archivebox").font(.caption2).help("Archived; waiting for the backup pool's copy") }
                    }
                    if item.category == .largeOldVideos, model.config.relief.lighterCopies, model.reliefRemovable.contains(item.id) {
                        Button("Lighter Copy") { model.lighterCopy(item) }.controlSize(.small)
                            .help("Replaces it in Photos with a 1080p copy. The copy is not in the original's albums and loses its edits.")
                    }
                }
            }
        }
        .padding(.leading, 24)
    }

    private var actions: some View {
        let toArchive = chosen.filter { !$0.isDriveFile && model.reliefArchived[$0.id] == nil }
        let ready = chosen.filter { model.reliefRemovable.contains($0.id) || $0.isDriveFile }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("1. Archive \(toArchive.count.formatted()) to Library…") { confirmArchive = toArchive }
                    .disabled(toArchive.isEmpty || model.config.photoLibraryRoot == nil || model.activity != nil)
                Button(model.config.relief.onlyFillAlbum ? "2. Add \(ready.count.formatted()) to \u{201C}\(ICloudRelief.albumName)\u{201D}" : "2. Remove \(ready.count.formatted()) from iCloud…") {
                    model.removeRelief(ready)
                }
                .disabled(ready.isEmpty || model.activity != nil)
            }
            Text("Step 2 only takes items whose archived files have a checked copy in the library and in the backup pool. Photos shows its own confirmation before deleting, and keeps deleted items in Recently Deleted for 30 days before iCloud frees the space. iCloud Drive files go to the Trash (History can undo).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Settings").font(.headline)
            Toggle("Only fill the \u{201C}\(ICloudRelief.albumName)\u{201D} album; I'll delete in Photos myself", isOn: binding(\.onlyFillAlbum))
            Stepper("Large videos: over \(model.config.relief.videoMinMB) MB", value: binding(\.videoMinMB), in: 50...5000, step: 50)
            Stepper("…and older than \(model.config.relief.videoMinAgeDays) days", value: binding(\.videoMinAgeDays), in: 30...3650, step: 30)
            Stepper("Screenshots older than \(model.config.relief.screenshotAgeDays) days", value: binding(\.screenshotAgeDays), in: 7...730, step: 7)
            Toggle("Offer lighter 1080p copies of family videos", isOn: binding(\.lighterCopies))
            Text("A lighter copy keeps the date, place and favorite, but not album membership or edits. The original stays in your library.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func binding<T>(_ kp: WritableKeyPath<ReliefSettings, T>) -> Binding<T> {
        Binding(get: { model.config.relief[keyPath: kp] }, set: { model.config.relief[keyPath: kp] = $0; model.saveConfig(); model.refreshRelief(analyze: false) })
    }

    private var cantSee: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What Hearthbox can't see").font(.headline)
            Label("iPhone and iPad backups: check their size and delete old ones in iCloud settings.", systemImage: "iphone")
            Label("Messages attachments: in iCloud settings, or Messages > Settings > Keep messages.", systemImage: "message")
            Button("Open iCloud Settings") { NSWorkspace.shared.open(AppModel.iCloudManageURL) }
        }
        .font(.callout)
    }
}
