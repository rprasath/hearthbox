import OrganizerCore
import SwiftUI

/// Sizes and counts for the folder picker, filled in as background walks finish. Kept for the
/// session (and on disk) so reopening the picker is instant.
@MainActor
final class FolderSurveys: ObservableObject {
    static let shared = FolderSurveys()
    @Published private(set) var summaries: [String: FolderSummary] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    private let cacheURL = LibraryConfig.supportDirectory.appendingPathComponent("folder-sizes.json")

    init() {
        if let d = try? Data(contentsOf: cacheURL), let s = try? JSONDecoder().decode([String: FolderSummary].self, from: d) {
            summaries = s.mapValues { var v = $0; v.complete = false; return v }   // shown at once, refreshed
        }
    }

    func request(_ path: String) {
        guard running[path] == nil, summaries[path]?.complete != true else { return }
        running[path] = Task.detached(priority: .utility) { [weak self] in
            let final = FolderTree.survey(path, isCancelled: { Task.isCancelled }) { s in
                Task { @MainActor in FolderSurveys.shared.summaries[path] = s }
            }
            await MainActor.run {
                guard let self else { return }
                self.summaries[path] = final
                self.running[path] = nil
                self.save()
            }
        }
    }

    func cancelAll() { running.values.forEach { $0.cancel() }; running.removeAll() }

    private func save() {
        try? JSONEncoder().encode(summaries.filter(\.value.complete)).write(to: cacheURL)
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
    }
}

/// The folder tree: tick what Hearthbox looks through. Used in setup and Settings > General.
struct FolderTreePicker: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var surveys = FolderSurveys.shared
    @State private var askFor: FolderNode?

    private var roots: [FolderNode] {
        FolderTree.roots(volumes: AppModel.externalVolumes().map(\.standardizedFileURL.path), reasons: model.folderTreeReasons)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = suggestion { suggestionBanner(s) }
            VStack(alignment: .leading, spacing: 0) {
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
        let candidates = roots.flatMap { [$0] + ($0.asksPermission ? [] : FolderTree.children(of: $0.path, reasons: model.folderTreeReasons)) }
        return candidates.lazy.filter { $0.autoReason == nil && rules.state($0.path) == .off }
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
    let node: FolderNode
    let depth: Int
    @State private var expanded: Bool
    @State private var children: [FolderNode]?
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

    private func loadChildren() {
        guard children == nil else { return }
        let path = node.path
        let reasons = model.folderTreeReasons
        Task.detached(priority: .userInitiated) {
            let list = FolderTree.children(of: path, reasons: reasons)
            await MainActor.run { children = list }
        }
    }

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
