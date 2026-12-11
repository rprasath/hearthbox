import AppKit
import OrganizerCore
import SwiftUI

/// Safety & Setup > Automations: what the rules suggest, the folders they watch and the rules.
struct AutomationsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Text("Hearthbox looks at new files in your inbox folders. Rules in Suggest mode list what they would do here and on Today; a rule only acts on its own when you set it to Automatic. Files changed in the last minute (still downloading) are never touched, and every change is in History with Undo.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            InboxSuggestionsSection()
            Section("Inbox folders") { InboxFoldersEditor() }
            Section("Rules") { InboxRulesEditor() }
        }
        .formStyle(.grouped)
        .navigationTitle("Automations")
        .onAppear { model.scheduleInboxCheck(after: 0) }
    }
}

private struct InboxSuggestionsSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Section {
            if model.inboxSuggestions.isEmpty {
                Text("Nothing to file right now.").foregroundStyle(.secondary)
            } else {
                ForEach(model.inboxSuggestions) { m in
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: m.item.path)).resizable().frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.item.name).lineLimit(1).truncationMode(.middle)
                            Text("\(m.ruleName) \u{2192} \(Self.shortFolder(m.move.to))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Skip") { model.dismissInbox([m]) }
                        Button("File") { model.approveInbox([m]) }
                    }
                    .onDrag { NSItemProvider(object: m.item.path.fileURL as NSURL) }
                    .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([m.item.path.fileURL]) } }
                }
            }
        } header: {
            HStack {
                Text("Suggestions")
                Spacer()
                if !model.inboxSuggestions.isEmpty {
                    Button("Skip All") { model.dismissInbox(model.inboxSuggestions) }
                    Button("File All (\(model.inboxSuggestions.count))") { model.approveInbox(model.inboxSuggestions) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    /// ".../Documents/Bills/x.pdf" → "Documents/Bills".
    static func shortFolder(_ path: String) -> String {
        let parts = (path as NSString).deletingLastPathComponent.split(separator: "/")
        return parts.suffix(2).joined(separator: "/")
    }
}

extension String {
    var fileURL: URL { URL(fileURLWithPath: self) }
}

/// The inbox folders, with one-click suggestions for Downloads, Desktop and ~/Hearthbox Inbox.
struct InboxFoldersEditor: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ForEach(model.config.inboxFolders, id: \.self) { path in
            HStack {
                Label((path as NSString).lastPathComponent, systemImage: "tray.and.arrow.down")
                    .foregroundStyle(FileManager.default.fileExists(atPath: path) ? .primary : .secondary)
                    .help(path)
                Spacer()
                Button("Remove") { model.removeInboxFolder(path) }
            }
        }
        let suggestions = LibraryConfig.defaultInboxFolders.filter { !model.config.inboxFolders.contains($0) }
        HStack {
            ForEach(suggestions, id: \.self) { p in
                Button("Add \((p as NSString).lastPathComponent)") { model.addInboxFolder(p) }
            }
            if !model.config.inboxFolders.contains(LibraryConfig.hearthboxInbox) {
                Button(FileManager.default.fileExists(atPath: LibraryConfig.hearthboxInbox) ? "Add Hearthbox Inbox" : "Create ~/Hearthbox Inbox") {
                    model.createHearthboxInbox()
                }
                .help("A folder to drop files into; Hearthbox files them by your rules")
            }
            Spacer()
            Button("Add Folder…") { model.addInboxFolder() }
        }
        Text("Only files directly in these folders are looked at, not their subfolders.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// The rules, each with Off / Suggest / Automatic. Turning on Automatic asks first.
struct InboxRulesEditor: View {
    @EnvironmentObject var model: AppModel
    @State private var editing: InboxRule?
    @State private var confirmAutomatic: InboxRule?

    var body: some View {
        ForEach(model.config.inboxRules) { rule in
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.name)
                    Text(rule.summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Mode", selection: Binding(get: { rule.mode }, set: { mode in
                    if mode == .automatic { confirmAutomatic = rule } else { model.setMode(mode, for: rule) }
                })) {
                    ForEach(RuleMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 230)
                Menu {
                    Button("Edit…") { editing = rule }
                    if rule.kind == .custom { Button("Delete", role: .destructive) { model.deleteRule(rule) } }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
        }
        HStack {
            Spacer()
            Button("New Rule…") { editing = InboxRule(name: "", topic: model.config.topics.first ?? "") }
        }
        .sheet(item: $editing) { rule in
            RuleEditorSheet(rule: rule, topics: model.config.topics) { model.saveRule($0) }
        }
        .alert("Let this rule act on its own?", isPresented: Binding(get: { confirmAutomatic != nil }, set: { if !$0 { confirmAutomatic = nil } }),
               presenting: confirmAutomatic) { rule in
            Button("Turn On Automatic") { model.setMode(.automatic, for: rule) }
            Button("Cancel", role: .cancel) {}
        } message: { rule in
            Text("\u{201C}\(rule.name)\u{201D} will move matching files without asking: \(rule.summary). Files changed in the last minute are left alone, nothing is deleted, and History can undo each batch.")
        }
    }
}

private struct RuleEditorSheet: View {
    @State var rule: InboxRule
    let topics: [String]
    let save: (InboxRule) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var extensionsText = ""
    @State private var useAge = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Name", text: $rule.name, prompt: Text("Bank statements"))
                if rule.kind == .custom {
                    Section("When a new file…") {
                        TextField("Name contains", text: $rule.nameContains, prompt: Text("statement"))
                        TextField("Extensions", text: $extensionsText, prompt: Text("pdf, docx"))
                        TextField("Text contains", text: $rule.textContains, prompt: Text("Chase Bank"))
                    }
                }
                if rule.kind == .documentTopic {
                    Section("When the AI is sure") {
                        Slider(value: $rule.minConfidence, in: 0.5...0.95, step: 0.05) {
                            Text("At least \(Int(rule.minConfidence * 100))% sure")
                        }
                    }
                }
                Section("Age") {
                    Toggle("Only files not changed for a while", isOn: $useAge)
                    if useAge {
                        Stepper("\(rule.olderThanDays ?? 1) days", value: Binding(get: { rule.olderThanDays ?? 1 }, set: { rule.olderThanDays = $0 }),
                                in: 1...365)
                    }
                }
                if rule.kind == .custom {
                    Section("…then move it to") {
                        Picker("Destination", selection: $rule.destination) {
                            Text("A topic folder").tag(InboxRule.Destination.topicFolder)
                            Text("Review").tag(InboxRule.Destination.review)
                        }
                        if rule.destination == .topicFolder {
                            Picker("Topic", selection: $rule.topic) {
                                ForEach(topics, id: \.self) { Text($0).tag($0) }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    rule.extensions = extensionsText.split(whereSeparator: { $0 == "," || $0 == " " })
                        .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() }.filter { !$0.isEmpty }
                    if !useAge { rule.olderThanDays = nil }
                    if rule.name.trimmingCharacters(in: .whitespaces).isEmpty { rule.name = "My rule" }
                    save(rule)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(rule.kind == .custom && rule.nameContains.isEmpty && extensionsText.isEmpty && rule.textContains.isEmpty && !useAge)
                .help("A rule needs at least one condition")
            }
            .padding()
        }
        .frame(width: 480, height: 520)
        .onAppear {
            extensionsText = rule.extensions.joined(separator: ", ")
            useAge = (rule.olderThanDays ?? 0) > 0
        }
    }
}
