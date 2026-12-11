import OrganizerCore
import SwiftUI

extension AppModel {
    /// New background-work settings take effect at once: the current batch finishes, then work
    /// starts again with the new order, switches and lanes.
    func backgroundSettingsChanged() {
        saveConfig()
        refreshQueueCounts()
        guard let task = queueTask else { startBackgroundWork(); return }
        task.cancel()
        Task {
            while queueTask != nil { try? await Task.sleep(nanoseconds: 200_000_000) }
            startBackgroundWork()
        }
    }

    func setBackgroundPriority(_ p: WorkPriority) { config.backgroundPriority = p; backgroundSettingsChanged() }
    func setBackgroundSpeed(_ s: WorkSpeed) { config.backgroundSpeed = s; backgroundSettingsChanged() }
    func setBackgroundJob(_ t: BackgroundToggle, on: Bool) {
        if on { config.backgroundOff.remove(t) } else { config.backgroundOff.insert(t) }
        backgroundSettingsChanged()
    }
}

/// Settings > Background work.
struct BackgroundWorkSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Picker("What comes first", selection: Binding(get: { model.config.backgroundPriority },
                                                              set: { model.setBackgroundPriority($0) })) {
                    ForEach(WorkPriority.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Text(priorityDetail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } header: { Text("Priority") }
            Section {
                Picker("Speed", selection: Binding(get: { model.config.backgroundSpeed }, set: { model.setBackgroundSpeed($0) })) {
                    ForEach(WorkSpeed.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Text("Gentle does one thing at a time. Faster runs a documents lane and a photos lane side by side, only while the Mac is plugged in, not in Low Power Mode and not running hot; otherwise it goes back to one lane on its own.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } header: { Text("Speed") }
            Section {
                ForEach(BackgroundToggle.allCases) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(t.label, isOn: Binding(get: { !model.config.backgroundOff.contains(t) },
                                                      set: { model.setBackgroundJob(t, on: $0) }))
                        Text(t.detail).font(.caption).foregroundStyle(t == .fingerprints && model.config.backgroundOff.contains(t) ? .orange : .secondary)
                    }
                }
                Toggle("Place names (looks up place names online)", isOn: Binding(get: { model.config.lookUpPlaceNames },
                                                                                   set: { model.config.lookUpPlaceNames = $0; model.backgroundSettingsChanged() }))
                Text("Search entries are always kept up to date: they are quick and search needs them.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Jobs") }
        }
        .formStyle(.grouped)
        .frame(minHeight: 420)
    }

    private var priorityDetail: String {
        switch model.config.backgroundPriority {
        case .balanced: return "Everything takes turns: a batch of fingerprints, then thumbnails, AI reading, faces, document text and so on, round after round. Documents can be read before the last video is fingerprinted."
        case .documentsFirst: return "Documents are fingerprinted, read by the AI, OCRed and searched first, in bigger batches. Photo work runs when documents have nothing left, and every few rounds."
        case .photosFirst: return "Photos and videos are fingerprinted, get thumbnails, faces, quality and search first, in bigger batches. Document work runs when photos have nothing left, and every few rounds."
        }
    }
}

/// A compact menu next to Pause (sidebar footer and menu bar).
struct BackgroundWorkMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            Picker("What comes first", selection: Binding(get: { model.config.backgroundPriority },
                                                          set: { model.setBackgroundPriority($0) })) {
                ForEach(WorkPriority.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Speed", selection: Binding(get: { model.config.backgroundSpeed }, set: { model.setBackgroundSpeed($0) })) {
                ForEach(WorkSpeed.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            SettingsButton(title: "Background Work Settings…", tab: .background)
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("What background work does first, and how fast")
    }
}
