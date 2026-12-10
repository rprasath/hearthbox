import AppKit
import OrganizerCore
import QuickLook
import SwiftUI

/// Restore from a backup: browse it by folder or search by name, see earlier versions of a file,
/// and copy files back to where they were or to a folder you choose. Never overwrites.
struct RestoreView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var destRoot: String = ""
    @State private var folder: String = ""
    @State private var query = ""
    @State private var entries: [BackupEntry] = []
    @State private var selection = Set<String>()
    @State private var versions: [BackupVersions.Version] = []
    @State private var quickLook: URL?

    private var available: [String] { model.availableBackupPaths }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Restore from Backup").font(.title2.bold())
                Spacer()
                if available.count > 1 {
                    Picker("From", selection: $destRoot) {
                        ForEach(available, id: \.self) { Text(($0 as NSString).lastPathComponent).tag($0) }
                    }
                    .frame(width: 220)
                }
                TextField("Search the backup by name", text: $query).textFieldStyle(.roundedBorder).frame(width: 240)
                    .onSubmit { load() }
            }
            .padding(16)
            if available.isEmpty {
                ContentUnavailableView("Backup not connected", systemImage: "externaldrive.badge.xmark",
                                       description: Text("Plug in your backup drive to restore files from it."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                breadcrumbs.padding(.horizontal, 16).padding(.bottom, 8)
                HSplitView {
                    List(entries, selection: $selection) { e in
                        HStack {
                            Image(systemName: e.isFolder ? "folder.fill" : "doc").foregroundStyle(e.isFolder ? .blue : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(e.name).lineLimit(1)
                                if !query.isEmpty {
                                    Text(((e.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                            }
                            Spacer()
                            if !e.isFolder { Text(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)).foregroundStyle(.secondary) }
                            Text(e.modified?.formatted(date: .abbreviated, time: .omitted) ?? "").foregroundStyle(.secondary).frame(width: 100, alignment: .trailing)
                        }
                        .tag(e.path)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            if e.isFolder { query = ""; folder = e.path; load() } else { quickLook = URL(fileURLWithPath: e.path) }
                        }
                    }
                    .frame(minWidth: 420)
                    detail.frame(minWidth: 240, idealWidth: 280)
                }
            }
            Divider()
            HStack {
                Text(summary).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Restore To…") { restoreTo() }.disabled(selection.isEmpty)
                Button("Restore to Original Place") { model.restoreFromBackup(Array(selection), destRoot: destRoot, into: nil); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty || !canRestoreInPlace)
                    .help(canRestoreInPlace ? "" : "Some of these came from a folder Hearthbox no longer looks after. Use Restore To….")
            }
            .padding(16)
        }
        .frame(minWidth: 820, minHeight: 540)
        .quickLookPreview($quickLook)
        .onAppear {
            destRoot = available.first ?? ""
            folder = destRoot
            load()
        }
        .onChange(of: destRoot) { _, d in folder = d; selection = []; load() }
        .onChange(of: selection) { _, s in
            if s.count == 1, let p = s.first, !(entries.first { $0.path == p }?.isFolder ?? true) {
                versions = BackupVersions.versions(of: p, destRoot: destRoot)
            } else {
                versions = []
            }
        }
        .onChange(of: query) { _, q in if q.isEmpty { load() } }
    }

    private var canRestoreInPlace: Bool {
        selection.allSatisfy { BackupBrowser.originalPath(of: $0, destRoot: destRoot, roots: model.config.sourceRoots) != nil }
    }

    private var summary: String {
        if selection.isEmpty { return "Select files or folders. Restoring never replaces a file: a name that's taken gets (2)." }
        if selection.count == 1, let p = selection.first,
           let o = BackupBrowser.originalPath(of: p, destRoot: destRoot, roots: model.config.sourceRoots) {
            return "Goes back to \((o as NSString).abbreviatingWithTildeInPath)"
        }
        return "\(selection.count) selected"
    }

    private var breadcrumbs: some View {
        let rel = folder.hasPrefix(destRoot) ? String(folder.dropFirst(destRoot.count)) : ""
        let parts = rel.split(separator: "/").map(String.init)
        return HStack(spacing: 4) {
            Button((destRoot as NSString).lastPathComponent) { folder = destRoot; query = ""; load() }.buttonStyle(.link)
            ForEach(parts.indices, id: \.self) { i in
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                Button(parts[i]) {
                    folder = ([destRoot] + parts[...i]).joined(separator: "/")
                    query = ""
                    load()
                }
                .buttonStyle(.link)
            }
            if !query.isEmpty { Text("· results for \u{201C}\(query)\u{201D}").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = selection.first, selection.count == 1, !(entries.first { $0.path == p }?.isFolder ?? true) {
                Text((p as NSString).lastPathComponent).font(.headline).lineLimit(2)
                Button("Quick Look") { quickLook = URL(fileURLWithPath: p) }
                Text("Earlier versions").font(.subheadline.weight(.semibold)).padding(.top, 6)
                if versions.isEmpty {
                    Text("None kept. When the file changes on your Mac, the copy it replaces is kept here.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    List(versions) { v in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(v.date.formatted(date: .abbreviated, time: .shortened))
                                Text(ByteCountFormatter.string(fromByteCount: v.size, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { quickLook = URL(fileURLWithPath: v.path) } label: { Image(systemName: "eye") }.buttonStyle(.borderless)
                            Button("Restore") { model.restoreFromBackup([v.path], destRoot: destRoot, into: nil); dismiss() }
                                .help("Copied next to the current file, with (2) in the name")
                        }
                    }
                }
            } else {
                Text("Double-click a folder to open it, or a file to look at it. Select a file to see its earlier versions.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
    }

    private func load() {
        selection = []
        let root = destRoot, dir = folder, q = query.trimmingCharacters(in: .whitespaces)
        Task {
            entries = await Task.detached(priority: .userInitiated) {
                q.isEmpty ? BackupBrowser.list(dir) : BackupBrowser.search(root, query: q)
            }.value
        }
    }

    private func restoreTo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Restore Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.restoreFromBackup(Array(selection), destRoot: destRoot, into: url.standardizedFileURL.path)
        dismiss()
    }
}
