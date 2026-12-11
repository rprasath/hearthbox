import AppKit
import OrganizerCore
import SwiftUI

/// Sizes and counts for the folder picker, filled in as background walks finish. Kept for the
/// session (and on disk) so reopening the picker is instant. At most two walks run at once (a
/// spinning disk read many times in parallel is slow for all of them), and the screen is told at
/// most four times a second.
@MainActor
final class FolderSurveys: ObservableObject {
    static let shared = FolderSurveys()
    @Published private(set) var summaries: [String: FolderSummary] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    private var queued: [String] = []
    private var pending: [String: FolderSummary] = [:]
    private var flushScheduled = false
    static let maxRunning = 2
    private let cacheURL = LibraryConfig.supportDirectory.appendingPathComponent("folder-sizes.json")

    init() {
        if let d = try? Data(contentsOf: cacheURL), let s = try? JSONDecoder().decode([String: FolderSummary].self, from: d) {
            summaries = s.mapValues { var v = $0; v.complete = false; return v }   // shown at once, refreshed
        }
    }

    func request(_ path: String) {
        guard running[path] == nil, !queued.contains(path), summaries[path]?.complete != true else { return }
        queued.append(path)
        startNext()
    }

    private func startNext() {
        // Newest requests first: those are the rows on screen now.
        while running.count < Self.maxRunning, let path = queued.popLast() {
            running[path] = Task.detached(priority: .utility) {
                var last = Date.distantPast
                let final = FolderTree.survey(path, isCancelled: { Task.isCancelled }) { s in
                    guard Date().timeIntervalSince(last) >= 0.5 else { return }
                    last = Date()
                    Task { @MainActor in FolderSurveys.shared.post(path, s) }
                }
                await MainActor.run {
                    let me = FolderSurveys.shared
                    if !Task.isCancelled { me.post(path, final) }
                    me.running[path] = nil
                    if final.complete { me.save() }
                    me.startNext()
                }
            }
        }
    }

    /// Updates are gathered and shown together, at most four times a second.
    private func post(_ path: String, _ s: FolderSummary) {
        pending[path] = s
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            var all = self.summaries
            for (k, v) in self.pending { all[k] = v }
            self.pending = [:]
            self.summaries = all
        }
    }

    func cancelAll() {
        running.values.forEach { $0.cancel() }
        running.removeAll()
        queued.removeAll()
    }

    private func save() {
        let done = summaries.filter(\.value.complete)
        let url = cacheURL
        Task.detached(priority: .utility) { try? JSONEncoder().encode(done).write(to: url) }
    }
}

/// The picker's top folders and their first level, worked out in the background (listing a drive
/// can take seconds while it spins up) and kept until a drive comes or goes.
@MainActor
final class FolderTreeModel: ObservableObject {
    static let shared = FolderTreeModel()
    @Published private(set) var roots: [FolderNode] = []
    /// Top folders and their children: the places a big untouched photo collection is looked for.
    @Published private(set) var candidates: [FolderNode] = []
    @Published private(set) var children: [String: [FolderNode]] = [:]
    private var loading: Task<Void, Never>?
    private var loadingChildren: Set<String> = []
    private var reasons: [String: String] = [:]

    func load(reasons: [String: String], force: Bool = false) {
        guard force || roots.isEmpty || reasons != self.reasons else { return }
        self.reasons = reasons
        loading?.cancel()
        loading = Task.detached(priority: .userInitiated) {
            let volumes = AppModel.externalVolumes().map(\.standardizedFileURL.path)
            let roots = FolderTree.roots(volumes: volumes, reasons: reasons)
            await MainActor.run { FolderTreeModel.shared.roots = roots; FolderTreeModel.shared.children = [:] }
            var candidates = roots
            for r in roots where !r.asksPermission {
                if Task.isCancelled { return }
                candidates += FolderTree.children(of: r.path, reasons: reasons)
            }
            let all = candidates
            await MainActor.run { FolderTreeModel.shared.candidates = all }
        }
    }

    func loadChildren(_ path: String) {
        guard children[path] == nil, !loadingChildren.contains(path) else { return }
        loadingChildren.insert(path)
        let reasons = self.reasons
        Task.detached(priority: .userInitiated) {
            let list = FolderTree.children(of: path, reasons: reasons)
            await MainActor.run {
                FolderTreeModel.shared.children[path] = list
                FolderTreeModel.shared.loadingChildren.remove(path)
            }
        }
    }
}

extension AppModel {
    /// Folders left out on purpose: Hearthbox's own backup folders.
    var folderTreeReasons: [String: String] {
        Dictionary(config.backupPaths.map { ($0, "Hearthbox backup") }, uniquingKeysWith: { a, _ in a })
    }

    /// First run with nothing chosen: tick Pictures, Documents, Desktop and iCloud Drive.
    func applyDefaultFolderTicksIfNew() {
        guard config.folders.filter({ $0.role != .backup }).isEmpty, !config.setupComplete else { return }
        setScanRules(FolderTree.defaultRules())
    }

    /// Applies new ticks (setup and Settings): ticked folders are scanned, unticked ones are not.
    func setScanRules(_ rules: ScanRules) {
        guard rules != config.scanRules else { return }
        config.scanRules = rules
        saveConfig()
        startWatching()
        scanSoon()
    }
}

/// The folder tree: tick what Hearthbox looks through. Used in setup and Settings > General.
struct FolderTreePicker: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var surveys = FolderSurveys.shared
    @ObservedObject private var tree = FolderTreeModel.shared
    @State private var askFor: FolderNode?

    private var roots: [FolderNode] { tree.roots }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = suggestion { suggestionBanner(s) }
            VStack(alignment: .leading, spacing: 0) {
                if roots.isEmpty { ProgressView().controlSize(.small).padding(4) }
                ForEach(roots) { node in
                    FolderTreeRow(node: node, depth: 0, startExpanded: node.path == FolderTree.homePath, askFor: $askFor)
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
            Text("Tick a folder to include everything in it, including folders added later. Untick a folder inside to leave it out. Sizes come from file names and sizes only; nothing is opened.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .alert(item: $askFor) { node in
            Alert(title: Text("Include \(node.name)?"),
                  message: Text("macOS will ask whether Hearthbox may read \(node.name). Click Allow so its files can be found. Hearthbox only reads them; nothing moves until you approve a plan."),
                  primaryButton: .default(Text("Include")) { tick(node, on: true, confirmed: true) },
                  secondaryButton: .cancel())
        }
        .onAppear { tree.load(reasons: model.folderTreeReasons) }
        .onReceive(NotificationCenter.default.publisher(for: NSWorkspace.didMountNotification, object: nil)
                    .merge(with: NotificationCenter.default.publisher(for: NSWorkspace.didUnmountNotification))) { _ in
            tree.load(reasons: model.folderTreeReasons, force: true)
        }
        .onDisappear { surveys.cancelAll() }
    }

    func tick(_ node: FolderNode, on: Bool, confirmed: Bool = false) {
        var r = model.config.scanRules
        r.set(node.path, on: on, autoExcluded: node.autoReason != nil)
        model.setScanRules(r)
    }

    /// A big photo collection in a folder that is not ticked.
    private var suggestion: (FolderNode, FolderSummary)? {
        let rules = model.config.scanRules
        return tree.candidates.lazy.filter { $0.autoReason == nil && rules.state($0.path) == .off }
            .compactMap { n in surveys.summaries[n.path].map { (n, $0) } }
            .first { $0.1.photos + $0.1.videos >= 500 }
    }

    private func suggestionBanner(_ s: (FolderNode, FolderSummary)) -> some View {
        HStack {
            Image(systemName: "lightbulb").foregroundStyle(.yellow)
            Text("**\(s.0.name)** has \((s.1.photos + s.1.videos).formatted()) photos and videos and is not ticked.")
            Spacer()
            Button("Include") { tick(s.0, on: true) }
        }
        .font(.callout)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.yellow.opacity(0.1)))
    }
}

private struct FolderTreeRow: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var surveys = FolderSurveys.shared
    @ObservedObject private var tree = FolderTreeModel.shared
    let node: FolderNode
    let depth: Int
    @State private var expanded: Bool
    private var children: [FolderNode]? { tree.children[node.path] }
    @Binding var askFor: FolderNode?

    init(node: FolderNode, depth: Int, startExpanded: Bool = false, askFor: Binding<FolderNode?>) {
        self.node = node; self.depth = depth
        _expanded = State(initialValue: startExpanded)
        _askFor = askFor
    }

    private var rules: ScanRules { model.config.scanRules }
    private var auto: Bool { node.autoReason != nil }
    private var state: ScanRules.State { rules.state(node.path, autoExcluded: auto) }
    /// Reading inside a folder macOS guards waits until you tick it.
    private var mayLook: Bool { !node.asksPermission || state != .off }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0)).font(.caption2.bold())
                        .frame(width: 12)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).opacity(auto ? 0 : 1).disabled(auto)
                .accessibilityLabel(expanded ? "Collapse \(node.name)" : "Expand \(node.name)")
                Button { toggle() } label: {
                    Image(systemName: state == .on ? "checkmark.square.fill" : state == .mixed ? "minus.square.fill" : "square")
                        .foregroundStyle(state == .off ? Color.secondary : Color.accentColor)
                        .font(.body)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(node.name), \(state == .on ? "included" : state == .mixed ? "partly included" : "not included")")
                Image(systemName: node.symbol).foregroundStyle(.secondary).frame(width: 16)
                Text(node.name).foregroundStyle(auto && state == .off ? .secondary : .primary).lineLimit(1)
                if let r = node.autoReason, state == .off {
                    Text(r).font(.caption).foregroundStyle(.secondary)
                    Button("Include") { toggle() }.buttonStyle(.link).font(.caption)
                }
                Spacer(minLength: 8)
                summaryText.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .padding(.leading, CGFloat(depth) * 18)
            .contentShape(Rectangle())
            .onAppear { if mayLook && !auto { surveys.request(node.path) } }
            .onChange(of: state) { _, _ in if mayLook && !auto { surveys.request(node.path) } }

            if expanded {
                if !mayLook {
                    Text("Tick \(node.name) to see what is inside (macOS asks first).")
                        .font(.caption).foregroundStyle(.secondary).padding(.leading, CGFloat(depth + 1) * 18 + 20).padding(.vertical, 2)
                } else {
                    ForEach(children ?? []) { c in
                        FolderTreeRow(node: c, depth: depth + 1, askFor: $askFor)
                    }
                    .onAppear { loadChildren() }
                    if children == nil { ProgressView().controlSize(.small).padding(.leading, CGFloat(depth + 1) * 18 + 20).onAppear { loadChildren() } }
                }
            }
        }
    }

    @ViewBuilder private var summaryText: some View {
        if !mayLook {
            Text("—")
        } else if let s = surveys.summaries[node.path] {
            HStack(spacing: 8) {
                if s.photos + s.videos > 0 { Label((s.photos + s.videos).formatted(), systemImage: "photo").labelStyle(.titleAndIcon) }
                if s.documents > 0 { Label(s.documents.formatted(), systemImage: "doc").labelStyle(.titleAndIcon) }
                if s.inCloud > 0 { Label(s.inCloud.formatted(), systemImage: "icloud").labelStyle(.titleAndIcon).help("\(s.inCloud) files are only in iCloud") }
                Text(ByteCountFormatter.string(fromByteCount: s.bytes, countStyle: .file) + (s.complete ? "" : "…"))
                    .frame(minWidth: 64, alignment: .trailing)
            }
        } else if !auto {
            Text("…")
        }
    }

    private func loadChildren() { tree.loadChildren(node.path) }

    private func toggle() {
        let on = state != .on
        if on && node.asksPermission && state == .off {
            askFor = node
            return
        }
        var r = rules
        r.set(node.path, on: on, autoExcluded: auto)
        model.setScanRules(r)
    }
}
