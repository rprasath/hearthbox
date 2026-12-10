import OrganizerCore
import SwiftUI

/// Safety & Setup > History: every batch of changes Hearthbox made, newest first, each with Undo.
struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirming: FileMover.Batch?

    var body: some View {
        Group {
            if model.history.isEmpty {
                ContentUnavailableView("No changes yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Every time Hearthbox moves, renames or tags files it is listed here, and you can undo it."))
            } else {
                List(model.history) { b in
                    HStack(spacing: 12) {
                        Image(systemName: b.isUndone ? "arrow.uturn.backward.circle" : "checkmark.circle")
                            .foregroundStyle(b.isUndone ? Color.secondary : Color.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.label).lineLimit(1)
                            Text(detail(b)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if b.isUndone {
                            Text("Undone").font(.callout).foregroundStyle(.secondary)
                        } else {
                            Button("Undo…") { confirming = b }
                                .help("Put these files back where they were, with their old names and tags")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("History")
        .navigationSubtitle("\(model.history.count) changes · Undo Last Move is ⌥⌘Z")
        .onAppear { model.reloadHistory() }
        .confirmationDialog("Undo \u{201C}\(confirming?.label ?? "")\u{201D}?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { b in
            Button("Put \(b.undoable.formatted()) files back") { model.undo(batch: b.batch) }
            Button("Cancel", role: .cancel) {}
        } message: { b in
            Text("Files go back to where they were before \(b.at.formatted(date: .abbreviated, time: .shortened)). Files you moved yourself since then are left alone.")
        }
    }

    private func detail(_ b: FileMover.Batch) -> String {
        var s = b.at.formatted(date: .abbreviated, time: .shortened) + " · \(b.count.formatted()) \(b.count == 1 ? "change" : "changes")"
        if !b.isUndone && b.undoable < b.count { s += " · \(b.undoable.formatted()) still to undo" }
        return s
    }
}
