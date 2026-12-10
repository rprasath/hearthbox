import AppKit
import OrganizerCore
import SwiftUI

/// A thumbnail from the Apple Photos library (only what is on this Mac; never downloaded).
struct ApplePhotoThumbnail: View {
    let asset: ApplePhotoAsset
    var size: CGFloat = 160
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(nsColor: .quaternaryLabelColor))
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: asset.isVideo ? "video" : "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .overlay(alignment: .topLeading) { ApplePhotosBadge().padding(4) }
        .overlay(alignment: .bottomTrailing) {
            if asset.isVideo {
                Text(Duration.seconds(asset.duration).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 4).background(.black.opacity(0.45), in: Capsule()).padding(4)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if asset.favorite { Image(systemName: "heart.fill").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(5) }
        }
        .task(id: asset.id) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                var resumed = false
                ApplePhotosLibrary.thumbnail(asset.id, size: size) { img in
                    if let img { image = img }
                    if !resumed { resumed = true; c.resume() }
                }
            }
        }
        .accessibilityLabel(Text("Apple Photos item from \(asset.bestDate.formatted(date: .abbreviated, time: .omitted))"))
    }
}

/// The small "Photos" mark on items from the Apple Photos library.
struct ApplePhotosBadge: View {
    var body: some View {
        Image(systemName: "photo.stack.fill")
            .font(.caption2).foregroundStyle(.white)
            .padding(3).background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))
            .help("In your Apple Photos library (read-only in Hearthbox)")
    }
}

/// Apple Photos items by month. Double-click (or the menu) opens one in Photos.
struct ApplePhotosGrid: View {
    let assets: [ApplePhotoAsset]
    var tileSize: CGFloat = 140

    private var months: [(title: String, assets: [ApplePhotoAsset])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: assets) { a -> Date in
            cal.date(from: cal.dateComponents([.year, .month], from: a.bestDate)) ?? .distantPast
        }
        return groups.keys.sorted(by: >).map { d in
            (d == .distantPast ? "No date" : d.formatted(.dateTime.month(.wide).year()), groups[d]!.sorted { $0.bestDate > $1.bestDate })
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                ForEach(months, id: \.title) { m in
                    Section {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileSize, maximum: tileSize), spacing: 3)], spacing: 3) {
                            ForEach(m.assets) { a in
                                ApplePhotoThumbnail(asset: a, size: tileSize)
                                    .onTapGesture(count: 2) { ApplePhotosLibrary.openInPhotos(a.id) }
                                    .contextMenu { Button("Open in Photos") { ApplePhotosLibrary.openInPhotos(a.id) } }
                                    .help(a.bestDate.formatted(date: .abbreviated, time: .shortened))
                            }
                        }
                    } header: {
                        HStack {
                            Text(m.title).font(.headline)
                            Text("\(m.assets.count)").foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.vertical, 4).background(.bar)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
    }
}

/// Apple Photos items shown on their own (from a map pin or a search).
struct ApplePhotosSheet: View {
    let title: String
    let assets: [ApplePhotoAsset]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ApplePhotosBadge()
                Text(title).font(.headline)
                Text("\(assets.count) in Apple Photos").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            ApplePhotosGrid(assets: assets)
        }
        .frame(minWidth: 720, minHeight: 520)
    }
}

/// When the Photos library is off or not allowed: what to do about it.
struct ApplePhotosAccessNote: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.config.includeApplePhotos && model.applePhotosAccess == .denied {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("macOS didn't give Hearthbox access to Photos.").font(.callout)
                Spacer()
                Button("Open Privacy Settings") { NSWorkspace.shared.open(ApplePhotosLibrary.privacySettingsURL) }
            }
        }
    }
}

/// Folder photos that are also in Photos, with the Photos copy beside each; extras to Review.
struct AlreadyInPhotosSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var unticked: Set<String> = []

    var body: some View {
        let items = model.alreadyInPhotos
        let assets = Dictionary(uniqueKeysWithValues: model.applePhotos.map { ($0.id, $0) })
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(items.count) folder photos are already in Apple Photos").font(.headline)
                Text("Same date, same size and the same picture as an item in your Photos library. The folder copies can go to Review (not the Trash); Photos is not touched.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            Divider()
            List(items) { item in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(get: { !unticked.contains(item.id) },
                                             set: { if $0 { unticked.remove(item.id) } else { unticked.insert(item.id) } }))
                        .labelsHidden()
                    Thumbnail(file: item.file, maxPixel: 160).frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 4))
                    Image(systemName: "equal").foregroundStyle(.secondary)
                    if let a = assets[item.assetID] {
                        ApplePhotoThumbnail(asset: a, size: 64).clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    VStack(alignment: .leading) {
                        Text(item.file.name).lineLimit(1)
                        Text(((item.file.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Open in Photos") { ApplePhotosLibrary.openInPhotos(item.assetID) }.buttonStyle(.borderless)
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                Button("Move \(items.count - unticked.count) to Review") {
                    model.moveAlreadyInPhotosToReview(items.filter { !unticked.contains($0.id) })
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(items.count == unticked.count)
            }
            .padding()
        }
        .frame(minWidth: 680, minHeight: 520)
    }
}

/// Settings and setup: the opt-in switch for the Apple Photos library.
struct ApplePhotosToggle: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Toggle("Include my Apple Photos library", isOn: Binding(get: { model.config.includeApplePhotos },
                                                              set: { model.setIncludeApplePhotos($0) }))
        Text("Read-only: Hearthbox shows your Photos library next to your folders and finds folder copies of photos already in it. It never changes the library and never downloads originals from iCloud. macOS asks once.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        ApplePhotosAccessNote()
        if model.config.includeApplePhotos && !model.applePhotos.isEmpty {
            Text("\(model.applePhotos.count.formatted()) items in Apple Photos.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
