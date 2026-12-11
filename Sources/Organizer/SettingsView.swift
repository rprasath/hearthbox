import AppKit
import OrganizerCore
import SwiftUI

/// The tabs of Hearthbox > Settings… (⌘,). Other screens link here instead of repeating controls.
enum SettingsTab: String, CaseIterable {
    case general, background, automations, aiSearch, backup, privacy, review

    /// The tab that holds this one's settings since 1.5.
    var merged: SettingsTab {
        switch self {
        case .general, .background, .automations, .review: return .general
        case .backup: return .backup
        case .aiSearch, .privacy: return .privacy
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("settingsTab") private var tab = SettingsTab.general.rawValue

    var body: some View {
        // Three tabs (plan v2). Links to the older tabs open the one that holds them now.
        TabView(selection: Binding(get: { SettingsTab(rawValue: tab)?.merged.rawValue ?? SettingsTab.general.rawValue },
                                   set: { tab = $0 })) {
            Form { GeneralSettings(); ReviewSettings(); AutomationsSettings() }
                .formStyle(.grouped).frame(minHeight: 520)
                .tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsTab.general.rawValue)
            Form { BackupSettings() }
                .formStyle(.grouped).frame(minHeight: 520)
                .tabItem { Label("Backup", systemImage: "externaldrive.badge.checkmark") }.tag(SettingsTab.backup.rawValue)
            Form { AISearchSettings(); PrivacySettings() }
                .formStyle(.grouped).frame(minHeight: 520)
                .tabItem { Label("Privacy and AI", systemImage: "hand.raised") }.tag(SettingsTab.privacy.rawValue)
        }
        .environmentObject(model)
        .frame(width: 600)
        .onChange(of: model.config) { _, _ in
            model.saveConfig()
            model.startWatching()
        }
    }
}

/// A button that opens Settings at a tab (used on screens that used to repeat a setting).
struct SettingsButton: View {
    let title: String
    let tab: SettingsTab
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(title) {
            UserDefaults.standard.set(tab.rawValue, forKey: "settingsTab")
            openSettings()
        }
    }
}

/// The chosen folders, with Add and Remove (Setup and Settings > General).
struct FolderListEditor: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FolderTreePicker()
            ApplePhotosToggle()
            HStack {
                Button("Add Another Folder…") { model.pickFolder(role: .everything) }
                    .help("A folder that is not in the list above, such as one on a network drive")
                if let b = model.config.backupFolder {
                    Label("Backup: \((b.path as NSString).abbreviatingWithTildeInPath)", systemImage: "externaldrive.badge.checkmark")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Backup Drive…") { model.pickFolder(role: .backup) }
            }
            ScanUnitsSummary()
            if !model.deniedFolders.isEmpty { AccessDeniedHelp(denied: model.deniedFolders) }
        }
    }
}

/// "Left out: 12 code projects (3.1 GB), 1 Photos library": folders kept whole, and the code backup choice.
struct ScanUnitsSummary: View {
    @EnvironmentObject var model: AppModel
    @State private var showList = false

    var body: some View {
        if !model.scanUnits.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: "shippingbox").foregroundStyle(.secondary)
                    Text(summary).font(.callout)
                    Button(showList ? "Hide" : "Show") { showList.toggle() }.buttonStyle(.link)
                }
                if showList {
                    ForEach(model.scanUnits) { u in
                        HStack {
                            Text(u.name).lineLimit(1)
                            Text(u.label).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: u.size, countStyle: .file) + (u.sizeCapped ? "+" : ""))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .help(u.path)
                    }
                    .padding(.leading, 24)
                }
                if model.scanUnits.contains(where: { $0.kind == .code }) {
                    Toggle("I write software: back up my code projects (never organized; build output is skipped)",
                           isOn: Binding(get: { model.config.backupCodeProjects },
                                         set: { model.config.backupCodeProjects = $0; model.saveConfig() }))
                }
            }
        }
    }

    private var summary: String {
        let groups = Dictionary(grouping: model.scanUnits, by: \.kind)
        var parts: [String] = []
        if let c = groups[.code] { parts.append("\(c.count) code project\(c.count == 1 ? "" : "s")") }
        if let a = groups[.appLibrary] { parts.append(a.count == 1 ? "1 app library (\(a[0].label))" : "\(a.count) app libraries") }
        if let v = groups[.virtualMachine] { parts.append("\(v.count) virtual machine\(v.count == 1 ? "" : "s")") }
        let bytes = model.scanUnits.reduce(Int64(0)) { $0 + $1.size }
        return "Kept whole, not organized: " + parts.joined(separator: ", ") + " (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))"
    }
}

/// Where organized files go and how photos are arranged (Setup and Settings > General).
struct OrganizeChoices: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Picker("Organized files go", selection: $model.config.organizeMode) {
            Text("In place: tidy subfolders inside each folder").tag(OrganizeMode.inPlace)
            Text("One library folder: gather everything in one place").tag(OrganizeMode.libraryFolder)
        }
        .pickerStyle(.radioGroup)
        if model.config.organizeMode == .libraryFolder {
            LibraryBaseRows()
        }
        Picker("Arrange photos and videos", selection: $model.config.photoLayout) {
            Text("By year and month").tag(PhotoLayout.byYear)
            Text("By event").tag(PhotoLayout.byEvent)
        }
        Toggle("Rename camera-named photos by date (IMG_1234.HEIC → 2024-12-22 18.14.05.heic)",
               isOn: $model.config.renamePhotosByDate)
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            Section("Folders") { FolderListEditor() }
            Section("Apple Photos") { ApplePhotosToggle() }
            Section("Organizing") {
                OrganizeChoices()
                Picker("Document folders", selection: $model.config.documentLayout) {
                    ForEach(DocumentLayout.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Add topic and person as Finder tags", isOn: $model.config.tagDocumentsInFinder)
            }
            Section("Watching") {
                Toggle("Notice changes in your folders while Hearthbox is open", isOn: $model.config.watchFolders)
                Text("New, changed and deleted files reach the library within seconds, without Scan Folders Now (⌘R). Pausing background work pauses watching too.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Menu bar") {
                Toggle("Show Hearthbox in the menu bar", isOn: $model.config.showMenuBarExtra)
                Toggle("Keep running in the menu bar when the window is closed", isOn: $model.config.keepRunningInMenuBar)
                    .disabled(!model.config.showMenuBarExtra)
                Text("Folder watching, automations and backups when the drive is plugged in keep working with the window closed. Quit from the menu bar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                Toggle("When a backup finishes or fails", isOn: $model.config.notifyBackup)
                Toggle("When an automation files something", isOn: $model.config.notifyAutomation)
                Toggle("When the last backup is over a week old and the drive isn't plugged in", isOn: $model.config.notifyBackupOverdue)
                Toggle("30 and 7 days before a document expires, renews or is due", isOn: $model.config.notifyImportantDates)
                HStack {
                    Text("macOS asks once, the first time Hearthbox has something to tell you.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Notification Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
            }
            Section("Updates") {
                Toggle("Check for new versions once a day", isOn: $model.config.checkForUpdates)
                HStack {
                    Text("Hearthbox \(AppModel.currentVersion). Asks GitHub only; nothing about you is sent.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { model.checkForUpdates(userAsked: true) }
                }
            }
        }
    }
}

private struct AutomationsSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            Section("Inbox folders") { InboxFoldersEditor() }
            Section("Rules") { InboxRulesEditor() }
        }
    }
}

private struct AISearchSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            Section("On-device AI") {
                LabeledContent("Reads documents with", value: model.aiEngineName)
                LabeledContent("Reads search questions with", value: model.questionEngineName)
                Text("Everything runs on this Mac. Apple Intelligence is used when this Mac has it; otherwise keyword rules.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Read All Documents Again") { model.readAllAgain() }
                        .help("Forget the AI's suggestions and read every document again in the background")
                }
            }
            Section("Spotlight") {
                Toggle("Show photos and documents in Spotlight", isOn: Binding(get: { model.config.spotlightEnabled }, set: { model.setSpotlight($0) }))
                Text("Opening a Spotlight result opens Hearthbox at that item. Sensitive documents follow the Privacy tab.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Don't read these folders") {
                if model.config.searchExcludedFolders.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(model.config.searchExcludedFolders, id: \.self) { p in
                    HStack {
                        Image(systemName: "folder")
                        Text((p as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { model.setSearchExclusions(model.config.searchExcludedFolders.filter { $0 != p }) } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.borderless).accessibilityLabel("Stop leaving out \(p)")
                    }
                }
                HStack {
                    Text("Names and dates of files in these folders stay searchable. \(model.searchIndexedCount.formatted()) files searchable.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Add Folder…") { model.addSearchExclusion() }
                }
            }
        }
    }
}

private struct BackupSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.config.backupsMigrated {
                Section("Backup 1 and Backup 2") {
                    BackupTargetsPanel()
                    Toggle("Back up automatically when a backup drive is plugged in", isOn: $model.config.autoBackupWhenDriveConnected)
                }
            } else {
            Section("Backup drive") {
                LabeledContent("Copy to") {
                    HStack {
                        Text(model.config.backupFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "No backup drive chosen")
                            .foregroundStyle(model.config.backupFolder == nil ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { model.pickFolder(role: .backup) }
                    }
                }
                Toggle("Back up automatically when the drive is plugged in", isOn: $model.config.autoBackupWhenDriveConnected)
                Toggle("Back up every file in my folders, not only photos, videos and documents", isOn: $model.config.backupAllFiles)
                Text("System, app, cache and hidden folders are still left out, as when Hearthbox scans.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Library files only in iCloud") {
                Text("When a library folder is in iCloud with Optimize Mac Storage on, some files are only in iCloud. Hearthbox downloads them a few at a time, keeping 10 GB free, so the backup pool can copy them.")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("Also download photos and videos larger than \(Int(model.config.pool.iCloudMediaLimitMB)) MB", isOn: $model.config.pool.downloadLargeFromICloud)
                Stepper("Warn when more than \(Int(model.config.pool.iCloudWarnGB)) GB would go into iCloud", value: $model.config.pool.iCloudWarnGB, in: 1...200, step: 1)
            }
            Section("Second backup place") {
                ForEach(model.config.extraBackupFolders, id: \.self) { p in
                    HStack {
                        Text((p as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove") { model.removeExtraBackupFolder(p) }
                    }
                }
                Button("Add…") { model.addExtraBackupFolder() }
                Text("Another drive, or a folder that iCloud Drive or Google Drive keeps in sync. Each place has its own status; files already there are not deleted when you remove it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            }
            Section("Versions") {
                Toggle("Thin out earlier versions (when off, every version is kept)", isOn: $model.config.pruneVersions)
                Stepper("One a day for \(model.config.versionPolicy.days) days", value: $model.config.versionPolicy.days, in: 1...60)
                    .disabled(!model.config.pruneVersions)
                Stepper("One a week for \(model.config.versionPolicy.weeks) weeks", value: $model.config.versionPolicy.weeks, in: 0...52)
                    .disabled(!model.config.pruneVersions)
                Stepper("One a month for \(model.config.versionPolicy.months) months", value: $model.config.versionPolicy.months, in: 0...120)
                    .disabled(!model.config.pruneVersions)
                Text("When a file changes, the copy it replaces is kept on the backup drive in a hidden .Hearthbox Versions folder, never overwritten. Thinning keeps the newest version in each day, week and month above and removes the rest; the current copy is never removed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Checking old copies") {
                Picker("Re-check every copy about", selection: $model.config.backupVerifyFraction) {
                    Text("Every week").tag(1.0 / 7)
                    Text("Every month").tag(1.0 / 30)
                    Text("Every three months").tag(1.0 / 90)
                }
                Text("Each backup re-reads a slice of older copies on the drive and compares fingerprints, so damage is found and the file copied again. Assumes about one backup a day.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct PrivacySettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            Section("Place names") {
                Toggle("Look up place names for photo locations", isOn: Binding(get: { model.config.lookUpPlaceNames }, set: { model.setLookUpPlaceNames($0) }))
                Text("Place names come from Apple Maps: Hearthbox sends rounded locations (about 10 km), never photos. Each place is looked up once.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Spotlight") {
                Toggle("Include tax, medical and ID documents in Spotlight",
                       isOn: Binding(get: { model.config.spotlightIncludesSensitive }, set: { model.setSpotlightIncludesSensitive($0) }))
                Text("Off: documents about tax, health or identity, and any with an ID number (Social Security, national ID, passport, account numbers), stay out of Spotlight, where their text could show to anyone at this Mac. They are still found in Hearthbox's own search.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Your data") {
                Text("The library index, thumbnails and settings stay in Application Support on this Mac, readable only by your user account. Nothing is uploaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ReviewSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            Section("Review") {
                Toggle("Move items parked for over 30 days to the Trash", isOn: $model.config.autoTrashReview)
                Text("Checked each time Hearthbox opens. Off unless you turn it on. Finder's Put Back still works from the Trash.")
                    .font(.caption).foregroundStyle(.secondary)
                if let root = model.config.reviewRoot {
                    LabeledContent("Review folder", value: (root as NSString).abbreviatingWithTildeInPath)
                }
            }
        }
    }
}
