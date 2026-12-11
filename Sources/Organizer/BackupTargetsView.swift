import AppKit
import OrganizerCore
import SwiftUI

/// Backup 1 and Backup 2: one card each, with the drive, its Photos, Videos and Documents
/// folders, what it needs and has free, and Start.
struct BackupTargetsPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            BackupTargetCard(slot: 1)
            BackupTargetCard(slot: 2)
            if let flag = model.backupCancel {
                HStack {
                    ProgressView(value: model.activityProgress ?? 0).frame(maxWidth: 360)
                    Text(model.activity ?? "").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Stop") { flag.set() }
                }
            }
            Text("Backups copy the library, not the old folders, so each file is copied once. Every copy is checked against its fingerprint; a file changed later keeps its earlier version in Versions on the drive. Backup copies an older backup left on the same drive are moved into these folders instead of copied again.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { model.refreshBackupTargets() }
    }
}

struct BackupTargetCard: View {
    @EnvironmentObject var model: AppModel
    let slot: Int

    var body: some View {
        let t = model.backupTarget(slot)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "externaldrive.fill.badge.timemachine").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Backup \(slot)").font(.headline)
                    Text(t.map { $0.isPluggedIn ? $0.name : "\($0.name) (not plugged in)" } ?? (slot == 1 ? "Not set up" : "Optional: a second drive, kept somewhere else"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(t == nil ? "Choose Drive…" : "Change Drive…") { model.chooseBackupDrive(slot) }
                if t != nil {
                    Menu {
                        Button("Stop Using This Drive") { model.setBackupTarget(slot, nil) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            if let t {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    folderRow("Photos", "photo", t.photos, .photos)
                    if model.config.videoLibraryRoot != model.config.photoLibraryRoot { folderRow("Videos", "video", t.videos, .videos) }
                    folderRow("Documents", "doc.text", t.documents, .documents)
                }
                status(t)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
    }

    private func folderRow(_ title: String, _ icon: String, _ path: String, _ kind: LibraryBases.Kind) -> some View {
        GridRow {
            Label(title, systemImage: icon).frame(width: 110, alignment: .leading)
            Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Button("Change…") { model.chooseBackupFolder(slot, kind: kind) }.controlSize(.small)
        }
        .font(.callout)
    }

    @ViewBuilder private func status(_ t: BackupTarget) -> some View {
        if let info = model.backupTargetInfo[slot] {
            let s = info.status
            HStack(spacing: 10) {
                if s.totalFiles == 0 && s.waitingForFingerprint == 0 {
                    Text("The library is empty so far: organize first, then back it up.").foregroundStyle(.secondary)
                } else if s.pendingFiles == 0 {
                    Label("All \(s.backedUp.formatted()) library files backed up", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(s.backedUp.formatted()) of \(s.totalFiles.formatted()) library files backed up")
                        Text("Needs \(bytes(s.pendingBytes))" + (info.free.map { " · \(bytes($0)) free" } ?? ""))
                            .font(.caption).foregroundStyle(info.free != nil && !info.fits ? .red : .secondary)
                    }
                }
                Spacer()
                if let last = t.lastRun {
                    Text("Last backup \(last.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                }
                Button(s.pendingFiles == 0 ? "Check Now" : "Start Backup \(slot)") { model.runBackupTargets(slot) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!t.isPluggedIn || model.activity != nil || !model.config.hasLibrary || s.totalFiles == 0)
            }
            .font(.callout)
            if info.free != nil && !info.fits {
                Text("\(t.name) doesn't have room for all of it: the backup copies what fits and stops, leaving \(bytes(DiskSpace.minimumFree)) free.")
                    .font(.caption).foregroundStyle(.red)
            }
            if s.waitingForFingerprint > 0 {
                Text("\(s.waitingForFingerprint.formatted()) library files are still being fingerprinted and are backed up after that.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}

/// The Backup screen from 1.4.0.
struct BackupTargetsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Backup").font(.largeTitle.bold())
                Text("Two backups on two different drives, neither of them the library's drive. Each has a folder for Photos, Videos and Documents.")
                    .foregroundStyle(.secondary)
                if !model.config.hasLibrary {
                    Label("Set up the library first (Organize in the guided setup): backups copy the library.", systemImage: "info.circle")
                        .foregroundStyle(.orange)
                }
                BackupTargetsPanel()
                Toggle("Back up automatically when a backup drive is plugged in", isOn: $model.config.autoBackupWhenDriveConnected)
                    .onChange(of: model.config.autoBackupWhenDriveConnected) { _, _ in model.saveConfig() }
            }
            .padding(24)
            .frame(maxWidth: 860, alignment: .leading)
        }
    }
}
