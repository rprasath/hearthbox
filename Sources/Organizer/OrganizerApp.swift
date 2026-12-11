import AppKit
import CoreSpotlight
import OrganizerCore
import SwiftUI

@main
struct OrganizerApp: App {
    @StateObject private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        MainThreadWatchdog.startIfEnabled()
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
        WindowGroup("Hearthbox", id: "main") {
            RootView()
                .environmentObject(model)
                .onAppear {
                    WindowSnapshot.startIfEnabled()
                    // Test-only: open a given screen (with HEARTHBOX_SNAPSHOT).
                    if WindowSnapshot.enabled, let s = ProcessInfo.processInfo.environment["HEARTHBOX_SNAPSHOT_SCREEN"],
                       let item = SidebarItem(rawValue: s) { model.screen = item }
                    appDelegate.model = model
                    NSApp.setActivationPolicy(.regular)
                }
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
        // Writes only real changes: SwiftUI sets this binding on every scene update, and writing the
        // same value would publish the config again and update the scenes again, without end.
        MenuBarExtra("Hearthbox", systemImage: "shippingbox", isInserted: Binding(
            get: { model.config.showMenuBarExtra },
            set: { if model.config.showMenuBarExtra != $0 { model.config.showMenuBarExtra = $0 } })) {
            MenuBarView().environmentObject(model)
        }
        .menuBarExtraStyle(.window)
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
    @State private var dropTargeted = false

    var body: some View {
        Group {
            if model.showGuide {
                GuideView()
            } else {
                VStack(spacing: 0) {
                    GuideBanner()
                    MainView()
                }
            }
        }
        .overlay(alignment: .bottom) { StatusBanner() }
        .overlay { if dropTargeted { DropHint() } }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            // Drags that start in Hearthbox (photos to an album, files out to Finder) are not "Sort these".
            guard model.config.isSetUp, !model.internalDragActive else { return false }
            Task { model.sortThese(await FileDrops.urls(from: providers)) }
            return true
        }
        .onChange(of: model.config) { _, _ in
            model.saveConfig()
            model.startWatching()  // new folders, or watching turned on or off
        }
    }
}

struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            VStack(spacing: 0) {
            if model.screen != .search {
                PlaceChips()
                Divider()
            }
            switch model.screen {
            case .library: LibraryView()
            case .allDocuments: AllDocumentsView()
            case .ask: AskView()
            case .toSort: DocumentsView()
            case .byPerson: FamilyView()
            case .photoDuplicates: DuplicatesView(scope: .media).id(DuplicateScope.media)
            case .documentDuplicates: DuplicatesView(scope: .documents).id(DuplicateScope.documents)
            case .protection: ProtectionView()
            case .oneLibrary: OneLibraryView()
            case .iCloudSpace: ICloudSpaceView()
            case .backup: if model.config.backupsMigrated { BackupTargetsView() } else { BackupView() }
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
            case .automations: AutomationsView()
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
                        if let c = model.scanCancel { Button("Stop") { c.set() }.help("Stop scanning; what was found so far is kept") }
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

/// Shown while files from Finder are dragged over the window.
struct DropHint: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if !model.internalDragActive {
            VStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 44))
                Text("Sort these into your library").font(.title2.bold())
                Text("You'll see the plan before anything moves.").foregroundStyle(.secondary)
            }
            .padding(30)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.accentColor.opacity(0.12))
            .allowsHitTesting(false)
        }
    }
}
