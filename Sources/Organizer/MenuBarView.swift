import AppKit
import OrganizerCore
import SwiftUI

/// Hearthbox in the menu bar: background work with Pause/Resume, the backup, what needs
/// attention (Today's cards) and a way back to the window.
struct MenuBarView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "shippingbox.fill").foregroundStyle(.tint)
                Text("Hearthbox").font(.headline)
                Spacer()
                if model.watcher?.isRunning == true {
                    Label("Watching", systemImage: "eye").font(.caption).foregroundStyle(.secondary)
                        .help("Changes in your folders reach the library as they happen")
                }
            }
            workRow
            Divider()
            backupRow
            let cards = TodayCards.cards(model.todayInputs).filter { $0.kind != .backup }.prefix(4)
            if !cards.isEmpty {
                Divider()
                Text("Needs you").font(.caption).foregroundStyle(.secondary)
                ForEach(Array(cards)) { c in
                    Button { open(c.target) } label: {
                        HStack {
                            Text(c.title).lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider()
            HStack {
                Button("Open Hearthbox") { open(nil) }.keyboardShortcut("o")
                Spacer()
                SettingsLink { Text("Settings…") }
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    @ViewBuilder private var workRow: some View {
        let paused = model.config.backgroundPaused
        HStack(alignment: .firstTextBaseline) {
            if let a = model.activity {
                ProgressView().controlSize(.small)
                Text(a).font(.callout).lineLimit(2)
            } else if let q = model.queue.label(paused: paused) {
                if model.queue.running && !paused { ProgressView().controlSize(.small) }
                Text(q).font(.callout).lineLimit(2)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(paused ? "Background work is paused" : "All caught up").font(.callout)
            }
            Spacer()
            BackgroundWorkMenu()
            Button(paused ? "Resume" : "Pause") {
                if paused { model.resumeBackgroundWork() } else { model.pauseBackgroundWork() }
            }
            .help(paused ? "Resume fingerprinting, AI reading and folder watching" : "Pause fingerprinting, AI reading and folder watching")
        }
    }

    @ViewBuilder private var backupRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "externaldrive.badge.checkmark")
            VStack(alignment: .leading, spacing: 2) {
                Text(backupText).font(.callout)
                if model.config.backupFolder != nil && model.backupDestination == nil {
                    Text("Backup drive not plugged in").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Back Up Now") { model.runBackup() }
                .disabled(model.backupDestination == nil || model.activity != nil)
        }
    }

    private var backupText: String {
        guard model.config.backupFolder != nil else { return "No backup set up" }
        guard let last = model.backupStatus?.lastBackup else { return "Not backed up yet" }
        return "Last backup " + last.formatted(.relative(presentation: .named))
    }

    private func open(_ screen: SidebarItem?) {
        if let screen { model.screen = screen }
        AppDelegate.showMainWindow(openWindow)
    }
}
