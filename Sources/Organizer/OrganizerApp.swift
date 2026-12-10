import AppKit
import CoreSpotlight
import OrganizerCore
import SwiftUI

@main
struct OrganizerApp: App {
    @StateObject private var model = AppModel()

    init() {
        Self.carryOverViewSettings()
        // Needed when launched with `swift run` so the window comes to the front.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    /// The app used to be called Organizer (bundle id com.example.organizer). Its view settings
    /// (Years/Months tab, photos per row…) are copied once into the new app's settings.
    private static func carryOverViewSettings() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "carriedOverOrganizerSettings"),
              Bundle.main.bundleIdentifier != "com.example.organizer",
              let old = UserDefaults(suiteName: "com.example.organizer") else { return }
        for key in ["browseTab", "gridColumns", "gridAspectFit", "collapsedSections"] where defaults.object(forKey: key) == nil {
            if let v = old.object(forKey: key) { defaults.set(v, forKey: key) }
        }
        defaults.set(true, forKey: "carriedOverOrganizerSettings")
    }

    var body: some Scene {
        WindowGroup("Hearthbox") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 640)
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    if let path = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
                        model.openFromSpotlight(path)
                    }
                }
        }
        Settings {
            SettingsView().environmentObject(model)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { model.checkForUpdates(userAsked: true) }
            }
            CommandGroup(after: .newItem) {
                Button("Scan Folders Now") { model.scanAll() }.keyboardShortcut("r")
                Button("Back Up Now") { model.runBackup() }.keyboardShortcut("b", modifiers: [.command, .shift])
            }
            CommandGroup(after: .textEditing) {
                Button("Search") { model.screen = .search; model.searchFocusRequest += 1 }
                    .keyboardShortcut("f")
            }
            // ⌘Z and ⇧⌘Z stay the system's, so typing in a text field undoes typing, never file
            // moves. Putting files back has its own item and shortcut, and Safety & Setup > History.
            CommandGroup(after: .undoRedo) {
                Divider()
                Button(model.lastUndoLabel.map { "Undo Last Move: \u{201C}\($0)\u{201D}" } ?? "Undo Last Move") { model.undoLast() }
                    .keyboardShortcut("z", modifiers: [.command, .option])
                    .disabled(model.lastUndoBatch == nil)
                Button("Show History") { model.screen = .history }
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.config.isSetUp {
                MainView()
            } else {
                SetupView()
            }
        }
        .overlay(alignment: .bottom) { StatusBanner() }
        .onChange(of: model.config) { _, _ in model.saveConfig() }
    }
}

struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            switch model.screen {
            case .library: LibraryView()
            case .allDocuments: AllDocumentsView()
            case .toSort: DocumentsView()
            case .byPerson: FamilyView()
            case .photoDuplicates: DuplicatesView(scope: .media).id(DuplicateScope.media)
            case .documentDuplicates: DuplicatesView(scope: .documents).id(DuplicateScope.documents)
            case .backup: BackupView()
            case .people: PeopleView()
            case .cleanup: CleanupView()
            case .space: SpaceView()
            case .memories: MemoriesView()
            case .places: PlacesView()
            case .similar: SimilarShotsView()
            case .freeUp: FreeUpSpaceView()
            case .search: SearchView()
            case .history: HistoryView()
            case .today: TodayView()
            case .review: ReviewView()
            }
        }
        .sheet(item: $model.pendingPlan) { plan in PlanPreviewSheet(plan: plan).environmentObject(model) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.screen = .search; model.searchFocusRequest += 1 } label: { Label("Search", systemImage: "magnifyingglass") }
                    .help("Search photos and documents (⌘F)")
            }
            ToolbarItem(placement: .status) {
                if let a = model.activity {
                    HStack(spacing: 8) {
                        if let p = model.activityProgress { ProgressView(value: p).frame(width: 80) } else { ProgressView().controlSize(.small) }
                        Text(a).font(.callout).foregroundStyle(.secondary)
                    }
                } else if let q = model.queue.label(paused: model.config.backgroundPaused) {
                    HStack(spacing: 8) {
                        if model.queue.running && !model.queue.waitingForLowPower { ProgressView().controlSize(.small) }
                        Text(q).font(.callout).foregroundStyle(.secondary)
                        PauseResumeButton()
                    }
                }
            }
        }
        .onAppear { if model.photos.isEmpty && model.documents.isEmpty { model.scanAll() } }
    }
}

/// Short message at the bottom of the window, with Undo when the last action moved files.
struct StatusBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let msg = model.lastMessage {
            HStack(spacing: 12) {
                Text(msg).font(.callout)
                if model.lastUndoBatch != nil { Button("Undo") { model.undoLast() } }
                Button { model.lastMessage = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(radius: 4, y: 2)
            .padding(.bottom, 16)
            .task(id: msg) {
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                if model.lastMessage == msg { model.lastMessage = nil }
            }
        }
    }
}
