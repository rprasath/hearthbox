import AppKit
import OrganizerCore
import SwiftUI

/// AI topic suggestions for documents, approved before anything moves (mockup screen 5).
struct DocumentsView: View {
    @EnvironmentObject var model: AppModel
    @State private var topicFilter: String?
    @State private var search = ""
    @State private var newTopic = ""
    @State private var addingTopic = false

    private var allTopics: [String] { model.config.topics + [Topics.needsYourCall] }

    private var rows: [DocumentSuggestion] {
        let q = search.lowercased()
        return model.documentSuggestions.filter { s in
            (topicFilter == nil || s.chosenTopic == topicFilter)
                && (q.isEmpty || s.file.name.lowercased().contains(q) || s.suggestion.summary.lowercased().contains(q))
        }
    }
    /// Files that will move and/or be renamed when the user approves.
    private var approvedCount: Int {
        model.documentSuggestions.filter { ($0.approved && !$0.needsUser) || $0.finalName != $0.file.name }.count
    }
    private var queueLabel: String? { model.queue.label(paused: model.config.backgroundPaused) }

    var body: some View {
        HStack(spacing: 0) {
            topicList.frame(width: 210)
            Divider()
            VStack(spacing: 0) {
                if !model.inboxSuggestions.isEmpty {
                    HStack {
                        Image(systemName: "wand.and.stars").foregroundStyle(.blue)
                        Text("Automations suggest filing \(model.inboxSuggestions.count) new file\(model.inboxSuggestions.count == 1 ? "" : "s") from your inbox folders.")
                            .font(.callout)
                        Spacer()
                        Button("Review") { model.screen = .automations }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.blue.opacity(0.08))
                    Divider()
                }
                if model.documentSuggestions.isEmpty {
                    ContentUnavailableView {
                        Label("\(model.documents.count) documents", systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text("The AI reads each file on your Mac in the background and suggests a topic folder and, for files with meaningless names, a clear new name. Suggestions appear here as they are ready. Nothing moves or is renamed until you approve.")
                    } actions: {
                        if model.queue.running, let q = queueLabel {
                            VStack(spacing: 6) {
                                ProgressView(value: model.queue.fraction ?? 0).frame(width: 260)
                                Text(q).font(.callout).foregroundStyle(.secondary)
                            }
                        } else {
                            Button(model.config.backgroundPaused ? "Resume reading" : "Suggest folders") { model.suggestTopics() }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.documents.isEmpty)
                        }
                    }
                } else {
                    table
                    footer
                }
            }
            // ContentUnavailableView is only as wide as its text; without this the topic list and the
            // message were centred together, leaving an empty band next to the sidebar.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("To sort")
        .navigationSubtitle(model.documentSuggestions.isEmpty ? "\(model.documents.count) documents"
                            : "\(model.documentSuggestions.count) files read by \(model.aiEngineName) · \(approvedCount) ready"
                              + (model.queue.pendingDocuments > 0 ? " · \(model.queue.pendingDocuments) still to read" : ""))
        .searchable(text: $search, prompt: "Search documents")
        .toolbar {
            ToolbarItemGroup {
                ScanWithIPhoneButton(title: "Scan")
                SettingsButton(title: "Folder Layout…", tab: .general)
                    .help("How approved documents are arranged (\(model.config.documentLayout.label)): change it in Settings > General")
                Button { model.readAllAgain() } label: { Label("Read again", systemImage: "sparkles") }
                    .help("Forget the AI's suggestions and read every document again in the background")
                    .disabled(model.activity != nil)
                Button("Approve \(approvedCount) Changes") { model.applyApprovedDocuments() }
                    .help("Move approved files to their topic folders and apply approved new names. One Undo puts everything back.")
                    .disabled(approvedCount == 0)
            }
        }
        .alert("New topic folder", isPresented: $addingTopic) {
            TextField("e.g. Car", text: $newTopic)
            Button("Add") {
                let t = newTopic.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty && !model.config.topics.contains(t) { model.config.topics.append(t) }
                newTopic = ""
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var topicList: some View {
        List(selection: $topicFilter) {
            Section("Topic folders") {
                ForEach(allTopics, id: \.self) { t in
                    HStack {
                        Label(t, systemImage: t == Topics.needsYourCall ? "questionmark.folder" : "folder")
                        Spacer()
                        Text("\(model.documentSuggestions.filter { $0.chosenTopic == t }.count)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(t)
                }
            }
            Button { addingTopic = true } label: { Label("New topic", systemImage: "plus") }
                .buttonStyle(.plain).foregroundStyle(Color.accentColor)
        }
        .listStyle(.sidebar)
    }

    private var table: some View {
        Table(rows) {
            TableColumn("") { s in
                Toggle("", isOn: Binding(get: { s.approved && !s.needsUser },
                                         set: { model.setApproved($0, for: s) }))
                    .labelsHidden()
                    .disabled(s.needsUser)
            }
            .width(24)
            TableColumn("File") { s in
                Label(s.file.name, systemImage: "doc").lineLimit(1).help(s.file.path)
                    .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([s.file.url]) } }
            }
            .width(min: 160, ideal: 220)
            TableColumn("Found in") { s in Text((s.file.root as NSString).lastPathComponent).foregroundStyle(.secondary) }
                .width(90)
            TableColumn("New name") { s in
                HStack(spacing: 4) {
                    Toggle("", isOn: Binding(get: { s.renameApproved }, set: { model.setRenameApproved($0, for: s) }))
                        .labelsHidden()
                        .disabled((s.newName ?? "").isEmpty)
                        .help("Rename when approved")
                    TextField(FileNames.isMeaningless(s.file.name) ? "Type a name" : "Keep name",
                              text: Binding(get: { s.newName ?? "" }, set: { model.setNewName($0, for: s) }))
                        .textFieldStyle(.plain)
                        .foregroundStyle(s.renameApproved ? .primary : .secondary)
                        .help(s.renameApproved ? "Will be renamed to \(s.finalName)" : "Name stays \(s.file.name)")
                }
            }
            .width(min: 160, ideal: 230)
            TableColumn("What the AI read") { s in Text(s.suggestion.summary).lineLimit(2).help(s.suggestion.summary) }
            TableColumn("Suggested folder") { s in
                Picker("", selection: Binding(get: { s.chosenTopic }, set: { model.setTopic($0, for: s) })) {
                    ForEach(allTopics, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
            }
            .width(min: 150, ideal: 190)
            TableColumn("Person") { s in
                Picker("", selection: Binding(get: { s.chosenPersonID ?? 0 }, set: { model.setPerson($0 == 0 ? nil : $0, for: s) })) {
                    Text(People.shared).tag(Int64(0))
                    ForEach(model.profiles) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .help(personHelp(s))
            }
            .width(min: 110, ideal: 140)
            TableColumn("Sure?") { s in
                let c = s.suggestion.confidence
                Text(c >= 0.75 ? "High" : c >= DocumentOrganizer.confidenceThreshold ? "Medium" : "Low")
                    .foregroundStyle(c >= 0.75 ? .green : c >= DocumentOrganizer.confidenceThreshold ? .orange : .red)
            }
            .width(60)
        }
    }

    private func personHelp(_ s: DocumentSuggestion) -> String {
        switch s.personSource {
        case .rules: return "Found from names, dates of birth or ID numbers in the document"
        case .ai: return "Suggested by the AI"
        case .user: return "Your choice"
        case .none: return model.profiles.isEmpty ? "Add your family under Documents → By person to sort by person" : "No one in particular"
        }
    }

    private var footer: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text("How sorting works").font(.callout.bold())
                Text("The AI (\(model.aiEngineName)) reads each file on your Mac in the background and suggests a topic folder, plus a clear name for files called things like IMG_1234 or a long code. Nothing moves or is renamed until you approve, and Undo restores both. Files it is unsure about wait in **\(Topics.needsYourCall)**. Change any suggestion and it remembers your choice for similar files.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        .padding(16)
    }
}
