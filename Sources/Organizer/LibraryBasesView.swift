import AppKit
import OrganizerCore
import SwiftUI

/// Where each kind goes and what it takes: per base, files and GB, iCloud upload, and drive room.
struct SizePreviewView: View {
    let preview: LibraryBases.Preview

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(preview.destinations) { d in
                HStack(spacing: 6) {
                    Image(systemName: d.isICloud ? "icloud" : "externaldrive").foregroundStyle(.secondary)
                    Text("\(d.files.formatted()) \(d.files == 1 ? "file" : "files"), \(gb(d.bytes)) → \((d.root as NSString).abbreviatingWithTildeInPath)")
                    if d.isICloud { Text("uploads to iCloud").font(.caption).foregroundStyle(.secondary) }
                }
                if d.shortBytes > 0 {
                    Label("\(gb(d.shortBytes)) short on that drive (\(gb(d.free)) free). Free some space or choose another folder.",
                          systemImage: "xmark.octagon").foregroundStyle(.red)
                }
            }
            if preview.iCloudWarning {
                let media = preview.destinations.contains { $0.isICloud && $0.mediaBytes > 0 }
                Label("\(gb(preview.iCloudBytes)) would go into iCloud; your iCloud plan may fill up."
                      + (media ? " Photos and videos are better kept in a folder outside iCloud." : ""),
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .font(.callout)
    }

    private func gb(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}

/// Documents, Photos and Videos folders, each with its drive, free space and an iCloud badge.
/// Used in Settings, setup and One library.
struct LibraryBaseRows: View {
    @EnvironmentObject var model: AppModel
    @State private var change: (kind: LibraryBases.Kind, path: String, count: Int)?

    var body: some View {
        Group {
            if !model.config.hasLibrary {
                LabeledContent("Library") {
                    VStack(alignment: .leading, spacing: 4) {
                        Button("Use Suggested Folders") { model.useSuggestedBases() }
                        let s = model.suggestedBases()
                        Text(LibraryBases.Kind.allCases.compactMap { k in s[k].map { "\(k.rawValue): \(($0 as NSString).abbreviatingWithTildeInPath)" } }
                            .joined(separator: "\n"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(LibraryBases.Kind.allCases) { k in row(k) }
        }
        .onAppear { model.refreshDriveFacts() }
        .confirmationDialog("Move what is already there?", isPresented: Binding(get: { change != nil }, set: { if !$0 { change = nil } }),
                            titleVisibility: .visible) {
            if let c = change {
                Button("Move \(c.count.formatted()) Files to the New Folder") { model.setBase(c.kind, to: c.path, moveExisting: true) }
                Button("Leave Them; Use the New Folder for New Files") { model.setBase(c.kind, to: c.path, moveExisting: false) }
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            if let c = change {
                Text("Your library has \(c.count.formatted()) \(c.kind.rawValue.lowercased()) in the current folder. Moving shows a preview first and History can undo it.")
            }
        }
    }

    private func row(_ k: LibraryBases.Kind) -> some View {
        LabeledContent("\(k.rawValue) folder") {
            HStack(alignment: .firstTextBaseline) {
                if let info = model.baseInfo(k) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text((info.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                            if info.isICloud {
                                Label("iCloud", systemImage: "icloud").font(.caption)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.blue.opacity(0.15)))
                            }
                        }
                        Text("\(info.drive) · \(ByteCountFormatter.string(fromByteCount: info.free, countStyle: .file)) free")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Not chosen yet").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Choose…") {
                    guard let p = model.pickBaseFolder(k), p != model.base(k) else { return }
                    let n = model.filesInBase(k).count
                    if n > 0 { change = (k, p, n) } else { model.setBase(k, to: p, moveExisting: false) }
                }
            }
        }
    }
}

/// One library: where the three bases are.
struct LibraryBasesSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Where the library lives").font(.headline)
            Text("Documents, photos and videos each have their own folder, on this Mac, a drive or iCloud. Documents in iCloud sync to your other devices; photos and videos are best kept outside iCloud, on a drive that stays connected.")
                .foregroundStyle(.secondary)
            Form { LibraryBaseRows() }.formStyle(.grouped).frame(maxWidth: 760)
        }
    }
}
