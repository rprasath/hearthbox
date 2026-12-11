import AppKit
import OrganizerCore
import SwiftUI

/// Home (plan v2): the totals, what is running now, and one row per folder showing how far
/// each stage has got (found, fingerprinted, duplicates, in the library, backed up), with the
/// library and its backups at the bottom.
struct HomeSection: View {
    @EnvironmentObject var model: AppModel
    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        let rows = model.chosenFolderProgress.filter { !model.config.isInLibrary($0.root) && !model.config.libraryRoots.contains($0.root) }
        let lib = model.config.libraryRoots.map { model.folderProgress[$0] ?? FolderProgress(root: $0) }
        VStack(alignment: .leading, spacing: 12) {
            TotalsStrip(files: rows.reduce(0) { $0 + $1.files }, bytes: rows.reduce(0) { $0 + $1.bytes },
                        photos: rows.reduce(0) { $0 + $1.photos }, videos: rows.reduce(0) { $0 + $1.videos },
                        documents: rows.reduce(0) { $0 + $1.documents }, folders: rows.count)
            nowBar
            HStack {
                if model.config.guideFinished, let w = model.weekly { Label(w.line, systemImage: "calendar").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Menu {
                    Button("Scan my whole Mac…") { model.addWholeMac() }
                    Divider()
                    Button("Photos folder…") { model.pickFolder(role: .photos) }
                    Button("Documents folder…") { model.pickFolder(role: .documents) }
                } label: { Label("Add Folder", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("A folder or drive to look through; it is scanned straight away")
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("Folder"); Text("Found"); Text("Fingerprint"); Text("Duplicates"); Text("In library"); Text("Backed up")
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Divider()
                ForEach(rows) { r in row(r, isLibrary: false) }
                if !lib.isEmpty {
                    Divider()
                    ForEach(lib) { r in row(r, isLibrary: true) }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
            if !model.config.backupTargets.isEmpty {
                HStack(spacing: 16) {
                    ForEach([1, 2], id: \.self) { slot in
                        if let t = model.backupTarget(slot) {
                            let s = model.backupTargetInfo[slot]?.status
                            Label("Backup \(slot) · \(t.name): " + (s.map { $0.totalFiles == 0 ? "nothing in the library yet" : $0.pendingFiles == 0 ? "up to date" : "\($0.pendingFiles.formatted()) to back up" } ?? "…")
                                  + (t.lastRun.map { ", last \($0.formatted(.relative(presentation: .named)))" } ?? ""),
                                  systemImage: t.isPluggedIn ? "externaldrive.fill" : "externaldrive")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Backup…") { model.screen = .backup }.controlSize(.small)
                }
            }
        }
        .onAppear {
            model.refreshFolderProgress()
            model.refreshBackupTargets()
            if model.folderPairs.isEmpty { model.refreshFolderPairs() }
        }
        .onReceive(timer) { _ in model.refreshFolderProgress() }
    }

    @ViewBuilder private var nowBar: some View {
        let now = model.activity ?? model.queue.label(paused: model.config.backgroundPaused)
        if let now {
            HStack(spacing: 8) {
                if model.activity != nil || (model.queue.running && !model.config.backgroundPaused) { ProgressView().controlSize(.small) }
                Text("Now: " + now).font(.callout).lineLimit(1)
                Spacer()
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
        }
    }

    private func row(_ r: FolderProgress, isLibrary: Bool) -> some View {
        let fp = r.fingerprinted + r.inCloud
        let extras = model.folderPairs.filter { $0.extraFolder == r.root || $0.extraFolder.hasPrefix(r.root + "/") }.reduce(0) { $0 + $1.extras.count }
        let here = FileManager.default.fileExists(atPath: r.root)
        return GridRow {
            Label(isLibrary ? "Library: " + (r.root as NSString).lastPathComponent : (r.root as NSString).abbreviatingWithTildeInPath,
                  systemImage: isLibrary ? "books.vertical" : (r.root.hasPrefix("/Volumes/") ? "externaldrive" : "folder"))
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(here ? .primary : .secondary)
                .help(here ? r.root : "\(r.root) (not plugged in)")
                .contextMenu {
                    Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: r.root) }
                    if !isLibrary, let f = model.config.folders.first(where: { $0.path == r.root }) {
                        Button("Remove from Hearthbox", role: .destructive) { model.removeFolder(f) }
                    }
                }
            Text("\(r.files.formatted()) · \(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file))").monospacedDigit()
            stage(done: fp, of: r.files)
            if isLibrary { Text("–").foregroundStyle(.secondary) }
            else if extras > 0 { Text("\(extras.formatted()) extra").foregroundStyle(.orange) }
            else { Text(r.fingerprintDone ? "None" : "–").foregroundStyle(.secondary) }
            stage(done: r.inLibrary, of: r.fingerprinted)
            if model.config.backupTargets.isEmpty { Text("No backup").foregroundStyle(.secondary) }
            else { stage(done: r.backedUp, of: r.fingerprinted) }
        }
        .font(.callout)
    }

    @ViewBuilder private func stage(done: Int, of total: Int) -> some View {
        if total == 0 { Text("–").foregroundStyle(.secondary) }
        else if done >= total { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        else {
            HStack(spacing: 4) {
                ProgressView(value: Double(done) / Double(total)).frame(width: 50)
                Text("\(Int((Double(done) / Double(total) * 100).rounded(.down)))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}
