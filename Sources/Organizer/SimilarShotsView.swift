import AppKit
import OrganizerCore
import SwiftUI

/// Similar shots (mockup 9): stacks of photos taken close together that look alike. The best one
/// is ticked with the reasons; tick more to keep them; the rest go to Review after a preview.
struct SimilarShotsView: View {
    @EnvironmentObject var model: AppModel
    @State private var selected: String?

    struct StackRow: Identifiable, Hashable {
        let id: String
        let title: String
        let subtitle: String
        let cover: IndexedFile
        let date: Date
    }

    private var rows: [StackRow] {
        let byPath = model.libraryByPath
        let df = DateFormatter()
        df.dateStyle = .medium
        return model.stacks.compactMap { id, paths -> StackRow? in
            let files = paths.compactMap { byPath[$0] }
            guard files.count > 1, let first = files.min(by: { $0.bestDate < $1.bestDate }),
                  let last = files.max(by: { $0.bestDate < $1.bestDate }), let cover = files.first else { return nil }
            let secs = Int(last.bestDate.timeIntervalSince(first.bestDate).rounded())
            let span = secs < 2 ? "" : secs < 90 ? " in \(secs) seconds" : " in \(Int((Double(secs) / 60).rounded())) minutes"
            let title = model.placeName(cover).map { "At \($0)" } ?? Self.timeTitle(first.bestDate)
            return StackRow(id: id, title: title, subtitle: "\(files.count) shots\(span) · \(df.string(from: first.bestDate))",
                            cover: cover, date: first.bestDate)
        }
        .sorted { $0.date > $1.date }
    }

    static func timeTitle(_ d: Date) -> String {
        let df = DateFormatter()
        df.setLocalizedDateFormatFromTemplate("EEEE j:mm")
        return df.string(from: d)
    }

    /// Extra shots (not the best) and their size, over all stacks.
    private var extras: (count: Int, bytes: Int64) {
        let byPath = model.libraryByPath
        var c = 0, b: Int64 = 0
        for paths in model.stacks.values where paths.count > 1 {
            for p in paths.dropFirst() where model.stackChoices[p] != true { c += 1; b += byPath[p]?.size ?? 0 }
        }
        return (c, b)
    }

    var body: some View {
        let rows = rows
        Group {
            if rows.isEmpty {
                ContentUnavailableView {
                    Label("No similar shots yet", systemImage: "square.stack.3d.down.right")
                } description: {
                    Text(emptyText)
                }
            } else {
                HSplitView {
                    List(rows, selection: $selected) { r in
                        HStack(spacing: 10) {
                            Thumbnail(file: r.cover).frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title).font(.headline).lineLimit(1)
                                Text(r.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(r.id)
                    }
                    .frame(minWidth: 260, idealWidth: 300, maxWidth: 380)
                    Group {
                        if let id = selected ?? rows.first?.id, let row = rows.first(where: { $0.id == id }) {
                            StackDetail(row: row) { next(after: id, in: rows) }
                        } else {
                            Text("Choose a stack").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("Similar shots")
        .navigationSubtitle(rows.isEmpty ? "" : "\(rows.count.formatted()) stacks · \(extras.count.formatted()) extra shots · \(ByteCountFormatter.string(fromByteCount: extras.bytes, countStyle: .file)) can be freed")
        .toolbar {
            Button("Keep Best in All Stacks…") { model.keepBestInAllStacks() }
                .disabled(rows.isEmpty)
                .help("Keeps the best (and any ticked) shot of every stack. The rest go to Review after a preview.")
        }
    }

    private var emptyText: String {
        if model.queue.pendingScores > 0 {
            return "The app is checking photo quality in the background (\(model.queue.pendingScores.formatted()) left). Stacks appear as it goes."
        }
        return "Photos taken within two minutes of each other that look alike are grouped here. Photos need a date taken."
    }

    private func next(after id: String, in rows: [StackRow]) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        selected = i + 1 < rows.count ? rows[i + 1].id : rows.first?.id
    }
}

private struct StackDetail: View {
    @EnvironmentObject var model: AppModel
    let row: SimilarShotsView.StackRow
    let onSkip: () -> Void
    @State private var quickLook: IndexedFile?

    var body: some View {
        let ranked = model.rankedStack(row.id)
        let keep = ShotRanking.kept(ranked, choices: model.stackChoices)
        VStack(alignment: .leading, spacing: 12) {
            Text(row.title).font(.title2.bold())
            Text("\(row.subtitle). The app ticked the best one. Tick more if you want to keep them.")
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                    ForEach(Array(ranked.enumerated()), id: \.element.path) { i, r in
                        if let f = model.file(r.path) {
                            ShotCard(file: f, best: i == 0, kept: keep.contains(r.path), reasons: r.reasonText) {
                                model.setKeep(!keep.contains(r.path), path: r.path)
                            }
                            .onTapGesture(count: 2) { NSWorkspace.shared.open(f.url) }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            Divider()
            HStack {
                Label("Shots you don't keep go to the Review folder, so you can undo. In the library this stack shows as one photo with a \"\(ranked.count) similar\" badge.",
                      systemImage: "arrow.uturn.backward.circle")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Skip") { onSkip() }
                let moving = ranked.count - keep.count
                Button("Keep \(keep.count), move \(moving)") { model.applyStack(row.id) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(moving == 0)
            }
        }
        .padding(20)
    }
}

private struct ShotCard: View {
    let file: IndexedFile
    let best: Bool
    let kept: Bool
    let reasons: String
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay { Thumbnail(file: file, maxPixel: 1024) }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(kept ? Color.accentColor : .clear, lineWidth: 3))
                .overlay(alignment: .topLeading) {
                    if best {
                        Text("Best").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.accentColor, in: Capsule()).foregroundStyle(.white).padding(8)
                    }
                }
            Toggle("Keep", isOn: Binding(get: { kept }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
            Text(reasons.isEmpty ? " " : reasons).font(.callout).foregroundStyle(best ? .primary : .secondary).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }
}
