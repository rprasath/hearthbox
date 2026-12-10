import AppKit
import OrganizerCore
import SwiftUI

/// Safety & Setup > Review: files Hearthbox parked instead of deleting them, grouped by why.
/// Restore puts them back where they were; Move to Trash asks first.
struct ReviewView: View {
    @EnvironmentObject var model: AppModel
    @State private var selected = Set<String>()
    @State private var confirmTrash = false

    private var chosen: [ReviewItem] { model.reviewItems.filter { selected.contains($0.id) } }
    private var reasons: [String] {
        Array(Set(model.reviewItems.map(\.reason))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    private var totalBytes: Int64 { model.reviewItems.reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if !model.reviewLoaded {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.reviewItems.isEmpty {
                    ContentUnavailableView("Nothing in Review", systemImage: "tray",
                                           description: Text("When you park duplicates, clutter or photos you don't want, they wait here instead of being deleted. Restore them or move them to the Trash when you're sure."))
                } else {
                    List(selection: $selected) {
                        ForEach(reasons, id: \.self) { reason in
                            let items = model.reviewItems.filter { $0.reason == reason }
                            Section {
                                ForEach(items) { row($0).tag($0.id) }
                            } header: {
                                HStack {
                                    Text(reason)
                                    Spacer()
                                    Text("\(items.count) · \(bytes(items.reduce(0) { $0 + $1.size }))")
                                    Button("Select all") { selected.formUnion(items.map(\.id)) }.buttonStyle(.link)
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(model.config.autoTrashReview ? "Items parked over 30 days go to the Trash when Hearthbox opens."
                                                  : "Nothing here is removed unless you choose to.")
                    .font(.callout).foregroundStyle(.secondary)
                SettingsButton(title: "Review Settings…", tab: .review)
                Spacer()
                if let root = model.config.reviewRoot, FileManager.default.fileExists(atPath: root) {
                    Button("Show Review Folder") { showInFinder(root) }.buttonStyle(.link)
                }
            }
            .padding(10)
        }
        .navigationTitle("Review")
        .navigationSubtitle("\(model.reviewItems.count) files · \(bytes(totalBytes)) · \(selected.count) selected")
        .toolbar {
            ToolbarItemGroup {
                Button { model.loadReview() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                Button("Restore…") { model.restoreFromReview(chosen); selected = [] }
                    .help("Put the selected files back where they were. Undo parks them again.")
                    .disabled(chosen.isEmpty || chosen.allSatisfy { $0.originalPath == nil })
                Button("Move to Trash…", role: .destructive) { confirmTrash = true }
                    .disabled(chosen.isEmpty)
            }
        }
        .onAppear { model.loadReview() }
        .confirmationDialog("Move \(chosen.count) \(chosen.count == 1 ? "file" : "files") to the Trash?",
                            isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) { model.trashFromReview(chosen); selected = [] }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(bytes(chosen.reduce(0) { $0 + $1.size })) will go to the Trash. Hearthbox can't undo this, but Finder's Put Back can until you empty the Trash.")
        }
    }

    private func row(_ i: ReviewItem) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: i.path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(i.name).lineLimit(1)
                Text(i.originalPath.map { "From " + ((($0 as NSString).deletingLastPathComponent) as NSString).abbreviatingWithTildeInPath }
                     ?? "Original place unknown")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text("Parked " + i.parkedAt.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
            Text(bytes(i.size)).font(.callout.monospacedDigit()).frame(width: 80, alignment: .trailing)
        }
        .contextMenu {
            Button("Show in Finder") { showInFinder(i.path) }
            if i.originalPath != nil { Button("Restore") { model.restoreFromReview([i]) } }
        }
    }

    private func showInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
