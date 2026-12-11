import AppKit
import OrganizerCore
import SwiftUI

extension AppModel {
    /// Records which drive each library and backup folder is on, then counts copies per file.
    func refreshProtection() {
        let index = self.index
        let sources = config.sourceRoots
        let library = config.libraryPath
        let backups = config.backupPaths
        Task.detached(priority: .utility) {
            let probe = SystemVolumeProbe()
            try? DriveStore.refresh(index: index, sources: sources, libraryPath: library, backups: backups, probe: probe)
            let drives = (try? DriveStore.all(index: index)) ?? []
            let report = try? Protection.report(index: index, physical: (try? DriveStore.physicalByLocation(index: index)) ?? [:])
            await MainActor.run {
                self.drives = drives
                self.protection = report
            }
        }
    }

    func watchDrivesForProtection() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            driveObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshProtection() }
            })
        }
    }
}

/// Safety & Setup > Protection: does every file have a second copy on another drive?
struct ProtectionView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if let r = model.protection, r.total > 0 {
                    groups(r)
                    drives
                    if !r.oneCopyFolders.isEmpty { oneCopy(r) }
                } else {
                    drives
                }
                HStack {
                    Button("Back Up Now") { model.runBackup() }
                        .disabled(model.availableBackupPaths.isEmpty || model.activity != nil)
                    Button("Backup Details…") { model.screen = .backup }
                    SettingsButton(title: "Backup Settings…", tab: .backup)
                }
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .navigationTitle("Protection")
        .onAppear { model.refreshProtection() }
    }

    private var header: some View {
        let r = model.protection
        let ok = r?.allProtected == true
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .font(.system(size: 40)).foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(r?.headline ?? "Counting copies…").font(.title2.bold())
                Text("A file is protected when a copy of it is on a second drive: a backup drive, another disk, or iCloud Drive. Two folders on the same disk count as one.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let r, r.unknownBackupDrives > 0 {
                    Text("\(r.unknownBackupDrives.formatted()) files were backed up before Hearthbox knew which drive that was. Plug the backup drive in once so they count.")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
        }
    }

    private func groups(_ r: ProtectionReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("By kind").font(.headline)
            ForEach(ProtectionReport.Group.allCases, id: \.self) { g in
                if let t = r.groups[g], t.total > 0 {
                    HStack {
                        Text(g.label).frame(width: 130, alignment: .leading)
                        ProgressView(value: Double(t.total - t.oneCopy), total: Double(t.total))
                            .tint(t.oneCopy == 0 ? .green : .orange)
                        Text(t.oneCopy == 0 ? "All \(t.total.formatted()) have two copies"
                                            : "\(t.oneCopy.formatted()) of \(t.total.formatted()) have one copy")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 220, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var drives: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drives").font(.headline)
            if model.drives.isEmpty { Text("No drives recorded yet.").foregroundStyle(.secondary) }
            ForEach(model.drives) { d in DriveRow(drive: d) }
        }
    }

    private func oneCopy(_ r: ProtectionReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Folders with files that have one copy").font(.headline)
            ForEach(r.oneCopyFolders.prefix(20)) { f in
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text((f.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(f.files.formatted()) files · \(ByteCountFormatter.string(fromByteCount: f.bytes, countStyle: .file))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: f.path) } label: { Image(systemName: "arrow.right.circle") }
                        .buttonStyle(.borderless).help("Show in Finder")
                }
            }
            if r.oneCopyFolders.count > 20 {
                Text("and \(r.oneCopyFolders.count - 20) more folders").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct DriveRow: View {
    let drive: DriveRecord

    var body: some View {
        let mounted = drive.isMounted
        HStack(spacing: 10) {
            Image(systemName: drive.isCloud ? "icloud" : drive.isInternal ? "laptopcomputer" : "externaldrive")
                .foregroundStyle(mounted ? Color.secondary : Color.orange).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(drive.name).bold()
                    Text(roleLabel).font(.caption).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                    if !mounted {
                        Text("Not plugged in · last seen \(drive.lastSeen.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                if drive.capacity > 0 {
                    ProgressView(value: Double(drive.capacity - drive.free), total: Double(drive.capacity))
                        .tint(Double(drive.free) / Double(drive.capacity) < 0.1 ? .red : .accentColor)
                    Text("\(ByteCountFormatter.string(fromByteCount: drive.free, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: drive.capacity, countStyle: .file))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(mounted ? Color.secondary.opacity(0.06) : Color.orange.opacity(0.08)))
    }

    private var roleLabel: String {
        switch drive.role {
        case .library: return "Library"
        case .pool: return "Backup"
        case .source: return "Your files"
        case .other: return "Other"
        }
    }
}

/// The Protection line on Today.
struct ProtectionTodayLine: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let r = model.protection, r.total > 0 {
            Button { model.screen = .protection } label: {
                Label(r.headline, systemImage: r.allProtected ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .foregroundStyle(r.allProtected ? .green : .orange)
            }
            .buttonStyle(.plain)
            .help("Open Protection")
        }
    }
}
