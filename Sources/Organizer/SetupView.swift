import AppKit
import OrganizerCore
import SwiftUI

/// First run, in two steps. 1: choose folders (macOS privacy prompts explained first) and start the
/// quick scan. 2: see what was found, then choose how to organize. Nothing moves in either step.
struct SetupView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("setupStep") private var step = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Step \(step) of 2").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if step == 2 { Button("Back") { step = 1 }.buttonStyle(.link) }
            }
            if step == 1 { ChooseFoldersStep(next: { step = 2 }) } else { FirstResultsStep() }
        }
        .padding(36)
        .frame(maxWidth: 780)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)).shadow(radius: 12))
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

private struct ChooseFoldersStep: View {
    @EnvironmentObject var model: AppModel
    let next: () -> Void
    @State private var denied: [String] = []

    private var sources: [String] { model.config.folders.filter { $0.role != .backup }.map(\.path) }
    private var home: String { FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path }
    /// Why Start is disabled, shown next to it; nil when it can start.
    private var blocker: String? {
        if sources.isEmpty { return "Add a folder (or Scan my whole Mac) to start." }
        if model.activity != nil { return "Busy: \(model.activity ?? "")" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Choose what to organize").font(.largeTitle.bold())
            Text("Pick the folders and drives that hold your photos and documents. Hearthbox only looks inside folders you choose, and nothing moves until you approve a plan.")
                .foregroundStyle(.secondary)
        }
        HStack {
            Button { model.addWholeMac() } label: { Label("Scan my whole Mac", systemImage: "desktopcomputer") }
                .help("Your home folder and any external drives. Apps, Library, caches and system files are skipped.")
            Button { model.pickFolder(role: .photos) } label: { Label("Add photos folder", systemImage: "photo") }
            Button { model.pickFolder(role: .documents) } label: { Label("Add documents folder", systemImage: "doc") }
            Button { model.pickFolder(role: .backup) } label: { Label("Backup drive", systemImage: "externaldrive") }
        }
        if !model.config.folders.isEmpty {
            FolderListEditor()
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        }
        VStack(alignment: .leading, spacing: 4) { ApplePhotosToggle() }

        let prompts = FolderAccess.promptedLocations(for: sources, home: home)
        if !prompts.isEmpty {
            Label {
                Text("macOS will ask whether Hearthbox may read **\(ListFormatter.localizedString(byJoining: prompts))**. Click **Allow** so those files can be found. Hearthbox only reads them; nothing moves until you approve.")
            } icon: { Image(systemName: "hand.raised").foregroundStyle(.blue) }
                .font(.callout)
        }
        if !denied.isEmpty { AccessDeniedHelp(denied: denied) }

        HStack {
            Label("AI runs on your Mac. Nothing is uploaded.", systemImage: "checkmark.shield")
                .font(.callout).foregroundStyle(.green)
            Spacer()
            if let blocker { Text(blocker).font(.callout).foregroundStyle(.secondary) }
            Button("Start first scan") {
                model.saveConfig()
                // Reading each folder now brings up the macOS prompts, one by one, before the scan.
                denied = FolderAccess.deniedFolders(sources, home: home)
                model.scanAll()
                next()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(blocker != nil)
        }
    }
}

/// What the quick scan found, and the organize choices.
private struct FirstResultsStep: View {
    @EnvironmentObject var model: AppModel
    @State private var denied: [String] = []

    private var home: String { FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path }
    private var blocker: String? {
        if model.activity != nil { return nil }  // can finish while scanning; it keeps going
        if model.config.organizeMode == .libraryFolder && model.config.libraryPath == nil {
            return "Choose a library folder, or pick In place."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.activity == nil ? "Here's what Hearthbox found" : "Looking through your folders…").font(.largeTitle.bold())
            Text("Fingerprints for duplicates, thumbnails and the AI reading documents continue quietly in the background; you can pause them any time.")
                .foregroundStyle(.secondary)
        }
        HStack(spacing: 12) {
            tile("\(model.photos.count.formatted())", "photos", "photo")
            tile("\(model.videos.count.formatted())", "videos", "video")
            tile("\(model.documents.count.formatted())", "documents", "doc.text")
            if model.cloudOnlyCount > 0 { tile("\(model.cloudOnlyCount.formatted())", "only in iCloud (not downloaded)", "icloud") }
        }
        if let a = model.activity {
            HStack { ProgressView().controlSize(.small); Text(a).font(.callout).foregroundStyle(.secondary) }
        }
        if !denied.isEmpty { AccessDeniedHelp(denied: denied) }

        VStack(alignment: .leading, spacing: 10) {
            Text("How should Hearthbox organize them?").font(.headline)
            Form { OrganizeChoices() }.formStyle(.columns)
            Text("You can change these any time in Settings (⌘,). Nothing moves until you open a plan and confirm it.")
                .font(.callout).foregroundStyle(.secondary)
        }

        HStack {
            Spacer()
            if let blocker { Text(blocker).font(.callout).foregroundStyle(.secondary) }
            Button("Open Hearthbox") {
                model.config.setupComplete = true
                model.saveConfig()
                model.startBackgroundWork()
                UserDefaults.standard.removeObject(forKey: "setupStep")
            }
            .keyboardShortcut(.defaultAction)
            .disabled(blocker != nil)
        }
        .onChange(of: model.activity) { _, a in
            if a == nil {
                let sources = model.config.folders.filter { $0.role != .backup }.map(\.path)
                denied = FolderAccess.deniedFolders(sources, home: home)
            }
        }
    }

    private func tile(_ n: String, _ label: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(n).font(.title.bold())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }
}

/// Shown when macOS refused access: which folders, and how to allow them.
struct AccessDeniedHelp: View {
    let denied: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("macOS didn't let Hearthbox read \(denied.count == 1 ? "this folder" : "these folders"):", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout.weight(.semibold))
            ForEach(denied, id: \.self) { Text("• " + ($0 as NSString).abbreviatingWithTildeInPath).font(.callout) }
            Text("Open System Settings > Privacy & Security > Files and Folders and turn on the folders for Hearthbox (for a whole-Mac scan, Full Disk Access also works). Then scan again.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Open Files and Folders") { NSWorkspace.shared.open(FolderAccess.filesAndFoldersURL) }
                Button("Open Full Disk Access") { NSWorkspace.shared.open(FolderAccess.fullDiskAccessURL) }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
    }
}
