import AppKit
import OrganizerCore
import SwiftUI

/// Duplicate photos with the best copy marked to keep (mockup screen 4).
struct DuplicatesView: View {
    @EnvironmentObject var model: AppModel
    /// Photos and videos, or documents and other files.
    let scope: DuplicateScope
    @State private var filter: DuplicateKind?
    @State private var kindFilter: FileKind?
    @State private var selectedID: String?
    @State private var showingAlreadyInPhotos = false

    /// This screen's groups (its scope only).
    private var scoped: [DuplicateGroup] { scope.filter(model.duplicateGroups) }
    private var groups: [DuplicateGroup] {
        scoped.filter { (filter == nil || $0.kind == filter) && (kindFilter == nil || $0.fileKind == kindFilter) }
    }
    private var selected: DuplicateGroup? {
        groups.first { $0.id == selectedID } ?? groups.first
    }
    private var reclaimable: Int64 { scoped.reduce(0) { $0 + $1.reclaimableBytes } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                chip("All \(scoped.count)", nil)
                chip("Exact copies \(scoped.filter { $0.kind == .exact }.count)", .exact)
                if scope == .media {
                    chip("Same photo, different quality \(scoped.filter { $0.kind == .sameImage }.count)", .sameImage)
                }
                Spacer()
                if scope == .media {
                    Picker("Kind", selection: $kindFilter) {
                        Text("Photos and videos").tag(FileKind?.none)
                        Text("Photos").tag(FileKind?.some(.photo))
                        Text("Videos").tag(FileKind?.some(.video))
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            if scope == .media && model.config.includeApplePhotos && !model.alreadyInPhotos.isEmpty {
                HStack {
                    ApplePhotosBadge()
                    Text("\(model.alreadyInPhotos.count) folder photos are already in your Apple Photos library.").font(.callout)
                    Spacer()
                    Button("Review Copies…") { showingAlreadyInPhotos = true }
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
                .background(Color.pink.opacity(0.07))
                Divider()
            }

            if scoped.isEmpty {
                ContentUnavailableView {
                    Label(model.duplicateGroups.isEmpty ? "No duplicates found yet" : "No duplicate \(scope == .media ? "photos or videos" : "documents")",
                          systemImage: "square.on.square")
                } description: {
                    Text(scope == .media ? "The app compares fingerprints and how photos look, so it also finds copies saved at a lower quality."
                         : "The app compares fingerprints, so only identical copies of documents and other files are listed here.")
                } actions: {
                    Button("Find duplicates") { model.findDuplicates() }.buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    List(groups, selection: $selectedID) { g in
                        HStack(spacing: 10) {
                            Group {
                                if g.fileKind == .photo { Thumbnail(file: g.keep, maxPixel: 120) }
                                else { Image(nsImage: NSWorkspace.shared.icon(forFile: g.keep.path)).resizable() }
                            }
                            .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 4))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(g.keep.name).font(.callout.bold()).lineLimit(1)
                                Text("\(g.all.count) copies · \(g.keep.bestDate.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .tag(g.id)
                    }
                    .frame(width: 280)
                    Divider()
                    if let g = selected { detail(g) } else { Spacer() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        // Keep the filter chips at the top instead of centred vertically.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $showingAlreadyInPhotos) { AlreadyInPhotosSheet().environmentObject(model) }
        .navigationTitle(scope == .media ? "Photo Duplicates" : "Document Duplicates")
        .navigationSubtitle("\(scoped.count) groups · \(ByteCountFormatter.string(fromByteCount: reclaimable, countStyle: .file)) can be freed"
                            + (model.queue.pendingFingerprints > 0 ? " · \(model.queue.pendingFingerprints.formatted()) files still being fingerprinted" : "")
                            + (model.cloudOnlyCount > 0 ? " · \(model.cloudOnlyCount.formatted()) in iCloud only, not compared" : ""))
        .toolbar {
            ToolbarItemGroup {
                Button { model.findDuplicates() } label: { Label("Find again", systemImage: "arrow.clockwise") }
                Button("Move All Extra Copies to Review") { model.moveExtrasToReview(groups) }
                    .disabled(groups.isEmpty)
            }
        }
    }

    private func chip(_ title: String, _ kind: DuplicateKind?) -> some View {
        Button(title) { filter = kind }
            .buttonStyle(.bordered)
            .tint(filter == kind ? .accentColor : .secondary)
    }

    private func detail(_ g: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(g.keep.name).font(.title3.bold())
                Text(g.kind == .exact ? "Identical files saved \(g.all.count) times. The app keeps the copy with the shortest path; click another to keep it instead."
                     : "The same photo saved \(g.all.count) times. The app picked the highest resolution and original details.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(g.all, id: \.path) { f in copyCard(f, best: f.path == g.keep.path, group: g) }
                }
            }
            Spacer()
            HStack(spacing: 10) {
                Text("Extra copies are parked in **Review** (Safety & Setup), never deleted: restore them there or undo. Click a copy to keep it instead.")
                    .font(.callout)
                Spacer()
                Button("Skip") { model.skip(g) }
                Button("Keep best, move \(g.extras.count)") { model.moveExtrasToReview([g]) }
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
        }
        .padding(20)
    }

    private func copyCard(_ f: IndexedFile, best: Bool, group: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if f.kind == .photo {
                    Thumbnail(file: f, maxPixel: 600, contentMode: .fit)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().aspectRatio(contentMode: .fit).padding(40)
                }
            }
                .frame(width: 240, height: 200)
                .background(Color.secondary.opacity(0.08))
            if best {
                Label("Keep · best quality", systemImage: "checkmark").font(.caption.bold())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor)).foregroundStyle(.white)
            } else {
                Text("Move to Review").font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color.secondary.opacity(0.15)))
            }
            Text(f.kind == .photo ? "\(f.pixelWidth ?? 0) × \(f.pixelHeight ?? 0) · \(f.url.pathExtension.uppercased())"
                                  : "\(f.url.pathExtension.uppercased()) · \(f.modified.formatted(date: .abbreviated, time: .omitted))").font(.callout.bold())
            Text(ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file)).font(.caption)
            Text(f.path).font(.caption).foregroundStyle(.secondary).lineLimit(2).frame(width: 240, alignment: .leading)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).stroke(best ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: best ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { model.keep(f, in: group) }
    }
}
