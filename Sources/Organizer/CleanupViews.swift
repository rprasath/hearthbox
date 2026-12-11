import AppKit
import OrganizerCore
import SwiftUI

/// Old installers, screenshots and forgotten files in Downloads and Desktop.
struct CleanupView: View {
    @EnvironmentObject var model: AppModel
    @State private var selected = Set<String>()

    private var chosen: [CleanupCandidate] { model.cleanupCandidates.filter { selected.contains($0.id) } }

    var body: some View {
        Group {
            if !model.cleanupScanned {
                ContentUnavailableView {
                    Label("Downloads & Desktop", systemImage: "tray.full")
                } description: {
                    Text("Finds installers and archives older than 30 days, screenshots, and files you have not opened for over a year. Nothing is deleted: you can park them in the Review folder or sort them into your library, and undo either.")
                } actions: {
                    Button("Look for clutter") { model.scanCleanup() }.buttonStyle(.borderedProminent).disabled(model.activity != nil)
                }
            } else if model.cleanupCandidates.isEmpty {
                ContentUnavailableView("All tidy", systemImage: "checkmark.circle", description: Text("Nothing to clean up in Downloads or Desktop."))
            } else {
                List(selection: $selected) {
                    ForEach(CleanupKind.allCases, id: \.self) { kind in
                        let items = model.cleanupCandidates.filter { $0.kind == kind }
                        if !items.isEmpty {
                            Section {
                                ForEach(items) { c in row(c).tag(c.id) }
                            } header: {
                                HStack {
                                    Text(kind.label)
                                    Spacer()
                                    Text("\(items.count) · \(bytes(items.reduce(0) { $0 + $1.size }))")
                                    Button("Select all") { selected.formUnion(items.map(\.id)) }.buttonStyle(.link)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Downloads & Desktop")
        .navigationSubtitle(model.cleanupScanned
                            ? "\(model.cleanupCandidates.count) files · \(bytes(model.cleanupCandidates.reduce(0) { $0 + $1.size })) · \(selected.count) selected"
                            : "Find clutter")
        .toolbar {
            ToolbarItemGroup {
                Button { model.scanCleanup() } label: { Label("Look again", systemImage: "arrow.clockwise") }
                    .disabled(model.activity != nil)
                Button("Sort into Library…") { model.sortCleanupIntoLibrary(chosen); selected = [] }
                    .help("Photos, videos and screenshots go to your photo library; documents wait in \(Topics.needsYourCall). Installers stay put.")
                    .disabled(chosen.isEmpty)
                Button("Move to Review…") { model.moveCleanupToReview(chosen); selected = [] }
                    .help("Park the selected files in the Review folder. Nothing is deleted.")
                    .disabled(chosen.isEmpty)
            }
        }
    }

    private func row(_ c: CleanupCandidate) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: c.path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.name).lineLimit(1)
                Text(((c.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(c.modified.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
            Text(bytes(c.size)).font(.callout.monospacedDigit()).frame(width: 80, alignment: .trailing)
        }
        .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: c.path)]) } }
    }
}

/// Where the space goes, and how much could be freed.
struct SpaceView: View {
    @EnvironmentObject var model: AppModel
    @State private var report: SpaceReport?

    var body: some View {
        ScrollView {
            if let r = report {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 14) {
                        tile("Photos", r.photos, "photo", .blue)
                        tile("Videos", r.videos, "video", .purple)
                        tile("Documents", r.documents, "doc.text", .orange)
                        tile("Installers", r.installers, "shippingbox", .gray)
                    }
                    stackedBar(r)
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "sparkles").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(bytes(r.freeable)) can be freed").font(.headline)
                            Text("\(bytes(r.duplicateBytes)) in extra duplicate copies, \(bytes(r.cleanupBytes)) in Downloads & Desktop clutter. Both are moved to Review, never deleted, so you decide.")
                                .font(.callout).foregroundStyle(.secondary)
                            HStack {
                                Button("Review duplicates") { model.screen = .photoDuplicates }
                                Button("Clean up Downloads & Desktop") { model.screen = .cleanup }
                            }
                        }
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.green.opacity(0.08)))
                    HStack(alignment: .top, spacing: 24) {
                        list("Largest folders", r.largestFolders, folders: true)
                        list("Largest files", r.largestFiles, folders: false)
                    }
                    if model.duplicateGroups.isEmpty || !model.cleanupScanned {
                        Text("Tip: run Find duplicates and the Downloads & Desktop check to include them in \"can be freed\".")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(24)
            } else {
                ProgressView().padding(60)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle("Disk Space")
        .navigationSubtitle(report.map { "\(bytes($0.total)) in photos, videos, documents and installers" } ?? "")
        .toolbar { Button { refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") } }
        .task { refresh() }
    }

    private func refresh() { report = model.spaceReport() }

    private func tile(_ title: String, _ size: Int64, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).foregroundStyle(color)
            Text(bytes(size)).font(.title2.bold())
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.08)))
    }

    private func stackedBar(_ r: SpaceReport) -> some View {
        GeometryReader { geo in
            let total = max(Double(r.total), 1)
            HStack(spacing: 2) {
                ForEach(Array([(r.photos, Color.blue), (r.videos, .purple), (r.documents, .orange), (r.installers, .gray)].enumerated()), id: \.offset) { _, part in
                    if part.0 > 0 {
                        RoundedRectangle(cornerRadius: 3).fill(part.1)
                            .frame(width: max(2, geo.size.width * Double(part.0) / total - 2))
                    }
                }
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    private func list(_ title: String, _ items: [SpaceReport.Item], folders: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(items.prefix(15)) { i in
                HStack {
                    Image(systemName: folders ? "folder" : "doc").foregroundStyle(.secondary)
                    Text(folders ? (i.path as NSString).abbreviatingWithTildeInPath : i.name).lineLimit(1).truncationMode(.middle)
                        .help(i.path)
                    Spacer()
                    if folders { Text("\(i.count) files").font(.caption).foregroundStyle(.secondary) }
                    Text(bytes(i.size)).monospacedDigit()
                }
                .font(.callout)
                .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: i.path)]) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shown before anything changes: a plain-English summary, the folders the files come from and
/// every change, each with a checkbox, then Confirm or Cancel. Unticking a file also unticks the
/// files that travel with it (a Live Photo's movie, a RAW's JPEG, edits).
struct PlanPreviewSheet: View {
    @EnvironmentObject var model: AppModel
    let plan: PendingPlan
    @State private var showAll = false
    /// `from` paths the user unticked.
    @State private var excluded = Set<String>()

    private var included: [PlannedMove] { plan.moves.filter { !excluded.contains($0.from) } }
    private var summary: PlanSummary { excluded.isEmpty ? plan.summary : PlanSummary.make(included, libraryRoot: model.config.libraryPath) }

    /// Source folder -> its moves, biggest first.
    private var folders: [(dir: String, moves: [PlannedMove])] {
        let grouped: [String: [PlannedMove]] = Dictionary(grouping: plan.moves) { (m: PlannedMove) -> String in
            (m.from as NSString).deletingLastPathComponent
        }
        let list: [(dir: String, moves: [PlannedMove])] = grouped.map { (dir: $0.key, moves: $0.value) }
        return list.sorted { (a, b) -> Bool in
            if a.moves.count != b.moves.count { return a.moves.count > b.moves.count }
            return a.dir < b.dir
        }
    }

    /// Moves that travel together (same folder and name): unticked as one.
    private var together: [String: [String]] {
        var byKey: [String: [String]] = [:]
        for m in plan.moves { if let k = AssetGroups.key(of: m.from) { byKey[k, default: []].append(m.from) } }
        var out: [String: [String]] = [:]
        for (_, paths) in byKey where paths.count > 1 { for p in paths { out[p] = paths } }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(plan.title).font(.title2.bold())
            summaryLines
            if let sizes = plan.sizes { SizePreviewView(preview: sizes) }
            if folders.count > 1 { foldersSection }
            changesSection
            Text("Nothing is deleted and files are never overwritten. Undo Last Move (⌥⌘Z) or Safety & Setup > History puts back folders, names and tags.")
                .font(.callout).foregroundStyle(.secondary)
            buttons
        }
        .padding(24)
        .frame(width: 640)
    }

    private var summaryLines: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(summary.lines, id: \.self) { line in
                Label(line, systemImage: icon(for: line))
            }
        }
        .font(.body)
    }

    private var foldersSection: some View {
        let list = folders
        return DisclosureGroup("From \(list.count) folders") {
            List(list, id: \.dir) { f in folderRow(f.dir, f.moves) }
                .frame(minHeight: 140, maxHeight: 220)
        }
    }

    private func folderRow(_ dir: String, _ moves: [PlannedMove]) -> some View {
        let kept = moves.filter { !excluded.contains($0.from) }.count
        return Toggle(isOn: folderBinding(moves)) {
            HStack {
                Text((dir as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(kept) of \(moves.count)").foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private var changesSection: some View {
        DisclosureGroup("Every change (\(included.count.formatted()) of \(plan.moves.count.formatted()))", isExpanded: $showAll) {
            List(Array(plan.moves.prefix(2000))) { m in changeRow(m) }
                .frame(minHeight: 220)
        }
    }

    private func changeRow(_ m: PlannedMove) -> some View {
        Toggle(isOn: fileBinding(m.from)) {
            VStack(alignment: .leading, spacing: 2) {
                Text((m.from as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                if m.isMove { Text("→ " + (m.to as NSString).abbreviatingWithTildeInPath).font(.caption) }
                if !m.addTags.isEmpty { Text("Tags: " + m.addTags.joined(separator: ", ")).font(.caption).foregroundStyle(.blue) }
            }
        }
    }

    private var buttons: some View {
        let count = included.count
        return HStack {
            if !excluded.isEmpty { Button("Tick all") { excluded = [] } }
            Spacer()
            Button("Cancel", role: .cancel) { model.pendingPlan = nil }.keyboardShortcut(.cancelAction)
            Button(excluded.isEmpty ? "Confirm" : "Confirm \(count.formatted())") {
                model.confirmPlan(plan, moves: excluded.isEmpty ? nil : included)
            }
            .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            .disabled(count == 0 || (excluded.isEmpty && plan.sizes?.blocked == true))
        }
    }

    private func fileBinding(_ from: String) -> Binding<Bool> {
        Binding(get: { !excluded.contains(from) }, set: { on in
            let all = together[from] ?? [from]
            if on { excluded.subtract(all) } else { excluded.formUnion(all) }
        })
    }

    private func folderBinding(_ moves: [PlannedMove]) -> Binding<Bool> {
        Binding(get: { moves.contains { !excluded.contains($0.from) } }, set: { on in
            let all = moves.flatMap { together[$0.from] ?? [$0.from] }
            if on { excluded.subtract(all) } else { excluded.formUnion(all) }
        })
    }

    private func icon(for line: String) -> String {
        if line.hasPrefix("Move") { return "arrow.right.doc.on.clipboard" }
        if line.hasPrefix("Rename") { return "pencil" }
        if line.hasPrefix("Tag") { return "tag" }
        return "ellipsis"
    }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
