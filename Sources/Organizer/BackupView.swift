import OrganizerCore
import SwiftUI

/// Two copies of everything (mockup screen 6).
struct BackupView: View {
    @EnvironmentObject var model: AppModel
    @State private var showRestore = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let dest = model.config.backupFolder {
                    header(dest)
                    HStack(spacing: 14) {
                        card(icon: "laptopcomputer", title: "Copy 1 · This Mac",
                             subtitle: model.config.sourceRoots.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "),
                             fraction: 1, detail: "\(model.backupStatus?.totalFiles ?? 0) files", status: "Main copy", ok: true)
                        card(icon: "externaldrive", title: "Copy 2 · \(dest.name)",
                             subtitle: model.backupStatus?.lastBackup.map { "Last backup \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Never backed up",
                             fraction: model.backupStatus?.fractionBackedUp ?? 0,
                             detail: (model.backupStatus?.pendingFiles ?? 0) == 0 ? "Up to date" : "Missing \(model.backupStatus?.pendingFiles ?? 0) files",
                             status: model.backupDestination == nil ? "Drive not connected" : "Copies match their fingerprints",
                             ok: model.backupDestination != nil)
                        ForEach(Array(model.config.extraBackupFolders.enumerated()), id: \.element) { i, p in
                            let s = model.extraBackupStatuses[p]
                            let there = FileManager.default.fileExists(atPath: p)
                            card(icon: p.contains("CloudStorage") || p.contains("Mobile Documents") ? "icloud" : "externaldrive",
                                 title: "Copy \(i + 3) · \((p as NSString).lastPathComponent)",
                                 subtitle: s?.lastBackup.map { "Last backup \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Never backed up",
                                 fraction: s?.fractionBackedUp ?? 0,
                                 detail: (s?.pendingFiles ?? 0) == 0 ? "Up to date" : "Missing \(s?.pendingFiles ?? 0) files",
                                 status: there ? "Copies match their fingerprints" : "Not available right now",
                                 ok: there)
                                .contextMenu { Button("Stop Backing Up Here") { model.removeExtraBackupFolder(p) } }
                        }
                    }
                    HStack {
                        Button { showRestore = true } label: { Label("Restore Files…", systemImage: "clock.arrow.circlepath") }
                            .disabled(model.availableBackupPaths.isEmpty)
                        if model.config.extraBackupFolders.isEmpty {
                            Button { model.addExtraBackupFolder() } label: { Label("Add a Second Backup Place…", systemImage: "plus") }
                                .help("Another drive, or a folder iCloud Drive or Google Drive keeps in sync")
                        }
                    }
                    if let s = model.backupStatus {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Waiting to be copied").font(.headline)
                            HStack(spacing: 10) {
                                stat("\(s.pendingPhotos)", "new or changed photos and videos")
                                stat("\(s.pendingDocuments)", "new or changed documents")
                                stat(ByteCountFormatter.string(fromByteCount: s.pendingBytes, countStyle: .file), "to copy")
                                if s.waitingForFingerprint > 0 {
                                    stat("\(s.waitingForFingerprint)", "waiting for their fingerprint, copied once checked")
                                }
                                if s.inCloud > 0 {
                                    stat("\(s.inCloud)", "only in iCloud: not downloaded to copy (iCloud keeps them)")
                                }
                            }
                        }
                    }
                    explainer
                } else {
                    ContentUnavailableView {
                        Label("No backup drive yet", systemImage: "externaldrive.badge.plus")
                    } description: {
                        Text("Choose a folder on your external drive or SSD. The app keeps a second copy of everything there.")
                    } actions: {
                        Button("Choose backup drive…") { model.pickFolder(role: .backup) }.buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, minHeight: 400)
                }
            }
            .padding(24)
        }
        .navigationTitle("Backup")
        .navigationSubtitle("Keep two copies of everything")
        .toolbar {
            ToolbarItem {
                Button { model.refreshBackupStatus() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
        }
        .onAppear { model.refreshBackupStatus(); model.backupDriveChosen() }
        .sheet(isPresented: $showRestore) { RestoreView().environmentObject(model) }
    }

    private func header(_ dest: SourceFolder) -> some View {
        let s = model.backupStatus
        let pending = s?.pendingFiles ?? 0
        let pct = Int(((s?.fractionBackedUp ?? 0) * 100).rounded(.down))
        return HStack(spacing: 14) {
            Image(systemName: pending == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 34)).foregroundStyle(pending == 0 ? .green : .orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(pending == 0 ? "You have 2 copies of all your files" : "You have 2 copies of \(pct)% of your files")
                    .font(.title3.bold())
                Text(pending == 0 ? "Everything on this Mac is also on \(dest.name)."
                     : "\(pending) new or changed files are only on your Mac. \(model.backupDestination == nil ? "Plug in the drive to back them up." : "")")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Button("Start Backup · \(ByteCountFormatter.string(fromByteCount: s?.pendingBytes ?? 0, countStyle: .file))") { model.runBackup(toChosenDrive: true) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.availableBackupPaths.isEmpty || model.activity != nil)
                if let sp = model.backupSpace {
                    Text("Needs \(ByteCountFormatter.string(fromByteCount: sp.needs, countStyle: .file)) · \(ByteCountFormatter.string(fromByteCount: sp.free, countStyle: .file)) free")
                        .font(.caption).foregroundStyle(sp.fits ? Color.secondary : Color.orange)
                    if !sp.fits { Text("Doesn't fit: choose a bigger drive or free space on it.").font(.caption).foregroundStyle(.orange) }
                }
            }
        }
    }

    private func card(icon: String, title: String, subtitle: String, fraction: Double, detail: String, status: String, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.title)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ProgressView(value: fraction)
            Text(detail).font(.caption)
            Label(status, systemImage: ok ? "checkmark" : "exclamationmark.triangle")
                .font(.caption).foregroundStyle(ok ? .green : .orange)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.3)))
    }

    private func stat(_ n: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(n).font(.title2.bold())
            Text(label).font(.caption)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
    }

    private var explainer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No need to recheck everything").font(.headline)
            Text("Every file gets a fingerprint once. Backups copy only new or changed files, and files you moved on your Mac are moved on the drive instead of copied again. Each backup also rechecks a small slice of older copies, so every file is checked about once a month. When a file changes, the copy it replaces is kept in Versions (one a day for a week, one a week for two months, one a month for a year) and can be restored.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text(model.config.autoBackupWhenDriveConnected ? "Backs up automatically when the drive is plugged in." : "Automatic backup is off.")
                    .font(.callout).foregroundStyle(.secondary)
                SettingsButton(title: "Backup Settings…", tab: .backup)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }
}
