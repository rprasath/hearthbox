import AppKit
import OrganizerCore
import SwiftUI

struct SidebarView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        // The list gets plain values and redraws only when they change. Progress updates from the
        // background queue (several a second during a whole-Mac scan) used to reload the whole
        // outline, and macOS could drop rows (the Duplicates row vanished from "Clean up").
        SidebarList(model: model, screen: model.screen, badges: SidebarBadges(model), folders: model.config.folders.filter { $0.role != .backup },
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
        // Four places (1.5.0); each place's screens are chips at the top of the window.
        List(selection: Binding<Place?>(get: { screen.place },
                                        set: { if let p = $0, p != screen.place { model.screen = p.chips(showPeople: showPeople)[0] } })) {
            ForEach(Place.allCases, id: \.self) { p in
                Label(p.title, systemImage: p.icon)
                    .badge(badge(p) > 0 ? Text("\(badge(p))") : nil)
                    .tag(p)
            }
        }
        .listStyle(.sidebar)
    }

    private func badge(_ p: Place) -> Int {
        switch p {
        case .home: 0
        case .photos: badges.photoDuplicates + badges.similar
        case .documents: badges.toSort + badges.documentDuplicates
        case .cleanUp: badges.automations
        }
    }
}

/// The chips of the current place, at the top of the window.
struct PlaceChips: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let place = model.screen.place
        let badges = SidebarBadges(model)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(place.chips(showPeople: model.faceEngine != nil), id: \.self) { item in
                    let n = count(item, badges)
                    Button { model.screen = item } label: {
                        HStack(spacing: 4) {
                            Text(item.chipTitle)
                            if n > 0 { Text("\(n)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(model.screen == item ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08)))
                        .foregroundStyle(model.screen == item ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private func count(_ item: Screen, _ b: SidebarBadges) -> Int {
        switch item {
        case .photoDuplicates: b.photoDuplicates
        case .documentDuplicates: b.documentDuplicates
        case .similar: b.similar
        case .toSort: b.toSort
        case .automations: b.automations
        default: 0
        }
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
