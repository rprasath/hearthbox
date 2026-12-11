import AppKit
import OrganizerCore
import SwiftUI

struct SidebarView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        // The list gets plain values and redraws only when they change. Progress updates from the
        // background queue (several a second during a whole-Mac scan) used to reload the whole
        // outline, and macOS could drop rows (the Duplicates row vanished from "Clean up").
        SidebarList(model: model, screen: model.screen, badges: SidebarBadges(model), folders: model.config.folders,
                    showPeople: model.faceEngine != nil)
            .equatable()
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    BackgroundWorkFooter()
                    if let s = model.backupStatus {
                        HStack(spacing: 6) {
                            Image(systemName: s.pendingFiles == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(s.pendingFiles == 0 ? .green : .orange)
                            Text(s.pendingFiles == 0 ? "2 copies of everything" : "\(s.pendingFiles) files have 1 copy")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(10)
                    }
                }
            }
    }
}

/// Counts shown next to sidebar rows. Worked out from lists already in memory: no database work.
struct SidebarBadges: Equatable {
    var photoDuplicates = 0
    var documentDuplicates = 0
    var similar = 0
    var toSort = 0
    var automations = 0

    @MainActor init(_ model: AppModel) {
        for g in model.duplicateGroups {
            if DuplicateScope.media.includes(g.fileKind) { photoDuplicates += 1 } else { documentDuplicates += 1 }
        }
        similar = model.stacks.count
        toSort = model.documentSuggestions.count
        automations = model.inboxSuggestions.count
    }
}

private struct SidebarList: View, Equatable {
    /// Used for actions only; not observed, so model changes do not redraw the list by themselves.
    let model: AppModel
    let screen: Screen
    let badges: SidebarBadges
    let folders: [SourceFolder]
    /// Face grouping needs macOS 27; on older systems the People row is left out.
    let showPeople: Bool
    /// Collapsed sections, remembered across launches.
    @AppStorage("collapsedSidebarSections") private var collapsed = ""

    nonisolated static func == (a: SidebarList, b: SidebarList) -> Bool {
        MainActor.assumeIsolated { a.screen == b.screen && a.badges == b.badges && a.folders == b.folders && a.showPeople == b.showPeople }
    }

    private func expanded(_ s: SidebarSection) -> Binding<Bool> {
        Binding(get: { !SidebarSection.decode(collapsed).contains(s) },
                set: { open in
                    var set = SidebarSection.decode(collapsed)
                    if open { set.remove(s) } else { set.insert(s) }
                    collapsed = SidebarSection.encode(set)
                })
    }

    private func row(_ title: String, _ icon: String, _ item: Screen, badge: Int = 0) -> some View {
        Label(title, systemImage: icon)
            .badge(badge > 0 ? Text("\(badge)") : nil)
            .tag(item)
    }

    var body: some View {
        List(selection: Binding<Screen?>(get: { screen }, set: { if let s = $0 { model.screen = s } })) {
            row("Today", "sun.max", .today)
                .help("What needs doing: documents to sort, duplicates, backup…")
            row("Search", "magnifyingglass", .search)
                .help("Search photos and documents (⌘F)")
            Section(isExpanded: expanded(.photos)) {
                row("Library", "photo.on.rectangle", .library)
                if showPeople { row("People", "person.crop.square", .people) }
                row("Memories", "sparkles.rectangle.stack", .memories)
                row("Places", "map", .places)
                row("Similar shots", "square.stack.3d.down.right", .similar, badge: badges.similar)
                row("Duplicates", "square.on.square", .photoDuplicates, badge: badges.photoDuplicates)
            } header: { Text(SidebarSection.photos.title) }
            Section(isExpanded: expanded(.documents)) {
                row("All documents", "doc.text", .allDocuments)
                row("Ask", "questionmark.bubble", .ask)
                    .help("Ask a question; the answer comes from your own documents, on this Mac")
                row("To sort", "tray.and.arrow.down", .toSort, badge: badges.toSort)
                row("By person", "person.2", .byPerson)
                row("Duplicates", "doc.on.doc", .documentDuplicates, badge: badges.documentDuplicates)
            } header: { Text(SidebarSection.documents.title) }
            Section(isExpanded: expanded(.macCleanup)) {
                row("Free up space", "externaldrive.badge.minus", .freeUp)
                row("Downloads & Desktop", "tray.full", .cleanup)
                row("Disk space", "chart.pie", .space)
            } header: { Text(SidebarSection.macCleanup.title) }
            Section(isExpanded: expanded(.safety)) {
                row("Protection", "checkmark.shield", .protection)
                    .help("Does every file have a second copy on another drive? Backup is here too.")
                row("One library", "square.stack.3d.up", .oneLibrary)
                    .help("Gather one copy of everything into one library, then clear the old copies safely")
                row("iCloud space", "icloud.and.arrow.down", .iCloudSpace)
                    .help("Free iCloud space: archive old videos, bursts and screenshots to your library first")
                row("Automations", "wand.and.stars", .automations, badge: badges.automations)
                    .help("Rules that file new downloads and documents for you")
                row("Review", "tray.2", .review)
                    .help("Files parked by Hearthbox instead of being deleted: restore them or move them to the Trash")
                row("History", "clock.arrow.circlepath", .history)
                    .help("Every change Hearthbox made, each with Undo")
                DisclosureGroup(isExpanded: expanded(.folders)) {
                    ForEach(folders) { f in
                        Label(f.name, systemImage: f.isExternal ? "externaldrive" : "folder")
                            .foregroundStyle(FileManager.default.fileExists(atPath: f.path) ? .primary : .secondary)
                            .help("\(f.role.label): \(f.path)")
                            .contextMenu {
                                Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: f.path) }
                                Button("Remove from app", role: .destructive) { model.removeFolder(f) }
                            }
                    }
                    Menu {
                        Button("Scan my whole Mac…") { model.addWholeMac() }
                        Divider()
                        Button("Photos folder…") { model.pickFolder(role: .photos) }
                        Button("Documents folder…") { model.pickFolder(role: .documents) }
                        Button("Backup drive…") { model.pickFolder(role: .backup) }
                    } label: {
                        Label("Add folder", systemImage: "plus")
                    }
                    .menuStyle(.borderlessButton)
                } label: {
                    Label("Your folders", systemImage: "folder.badge.gearshape")
                }
            } header: { Text(SidebarSection.safety.title) }
        }
        .listStyle(.sidebar)
    }
}

/// Background fingerprinting / AI reading progress with Pause and Resume.
struct BackgroundWorkFooter: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let label = model.queue.label(paused: model.config.backgroundPaused) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    BackgroundWorkMenu()
                    PauseResumeButton()
                }
                if let f = model.queue.fraction { ProgressView(value: f).controlSize(.small) }
            }
            .padding(.horizontal, 10).padding(.top, 8)
        }
    }
}

struct PauseResumeButton: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.config.backgroundPaused {
            Button { model.resumeBackgroundWork() } label: { Image(systemName: "play.fill") }
                .buttonStyle(.borderless).help("Resume background work").accessibilityLabel("Resume background work")
        } else {
            Button { model.pauseBackgroundWork() } label: { Image(systemName: "pause.fill") }
                .buttonStyle(.borderless).help("Pause background work").accessibilityLabel("Pause background work")
        }
    }
}
