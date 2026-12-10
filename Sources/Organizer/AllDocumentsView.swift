import AppKit
import OrganizerCore
import QuickLook
import SwiftUI

/// Every indexed document, grouped by the topic folder it is in (or is going to), with a filter
/// that matches names and, through the search index, the text inside.
struct AllDocumentsView: View {
    @EnvironmentObject var model: AppModel
    @State private var groups: [(topic: String, files: [IndexedFile])] = []
    @State private var topic: String?
    @State private var filter = ""
    @State private var contentMatches: Set<String>?
    @State private var quickLook: URL?

    private var shown: [IndexedFile] {
        let files = topic.flatMap { t in groups.first { $0.topic == t }?.files } ?? groups.flatMap(\.files)
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return files }
        return files.filter { $0.name.lowercased().contains(q) || (contentMatches?.contains($0.path) ?? false) }
    }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $topic) {
                Section("Topic folders") {
                    HStack { Label("All documents", systemImage: "doc.on.doc"); Spacer(); count(groups.reduce(0) { $0 + $1.files.count }) }
                        .tag(String?.none)
                    ForEach(groups, id: \.topic) { g in
                        HStack {
                            Label(g.topic, systemImage: g.topic == DocumentTopics.notReadYet ? "hourglass"
                                  : g.topic == Topics.needsYourCall ? "questionmark.folder" : "folder")
                            Spacer()
                            count(g.files.count)
                        }
                        .tag(String?.some(g.topic))
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(width: 220)
            Divider()
            if groups.isEmpty {
                ContentUnavailableView("No documents yet", systemImage: "doc.text",
                                       description: Text("Add a documents folder under Safety & Setup → Your folders."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(shown) { f in
                    Button { quickLook = f.url } label: { DocumentResultRow(result: SearchResult(file: f, snippet: "", score: 0)) }
                        .buttonStyle(.plain)
                        .onDrag { NSItemProvider(object: f.url as NSURL) }
                        .contextMenu {
                            Button("Quick Look") { quickLook = f.url }
                            Button("Open") { NSWorkspace.shared.open(f.url) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(topic ?? "All Documents")
        .navigationSubtitle("\(shown.count.formatted()) documents")
        .searchable(text: $filter, prompt: "Filter by name or text")
        .quickLookPreview($quickLook, in: shown.map(\.url))
        .task(id: GroupKey(documents: model.documents.count, suggestions: model.documentSuggestions.count)) { regroup() }
        .task(id: filter) {
            let q = filter.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { contentMatches = nil; return }
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
            var f = SearchQuery.parse(q)
            f.kinds = [.document]
            let r = await model.runSearch(f)
            if !Task.isCancelled { contentMatches = Set(r.documents.map(\.file.path)) }
        }
    }

    private struct GroupKey: Hashable { let documents: Int; let suggestions: Int }

    private func count(_ n: Int) -> some View { Text(n.formatted()).font(.caption).foregroundStyle(.secondary) }

    private func regroup() {
        let chosen = Dictionary(model.documentSuggestions.map { ($0.file.path, $0.chosenTopic) }, uniquingKeysWith: { a, _ in a })
        let analyses = (try? model.index.analyses()) ?? [:]
        let root = model.config.documentLibraryRoot
        groups = DocumentTopics.group(model.documents) { f in
            DocumentTopics.topic(of: f, libraryRoot: root, chosen: chosen[f.path], analysis: analyses[f.path])
        }
        if let t = topic, !groups.contains(where: { $0.topic == t }) { topic = nil }
    }
}

/// A family member's documents, next to their profile.
struct PersonDocumentsList: View {
    @EnvironmentObject var model: AppModel
    let person: FamilyProfile
    @State private var files: [IndexedFile] = []
    @State private var quickLook: URL?
    private var paths: Set<String> { Set(files.map(\.path)) }
    @State private var showExport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(person.name)'s documents").font(.headline)
                Spacer()
                Button { showExport = true } label: { Label("Export…", systemImage: "lock.doc") }
                    .disabled(files.isEmpty)
                    .help("An encrypted disk image of \(person.name)'s documents in topic folders, to keep or share")
            }
            .padding(12)
            let dates = model.upcomingDates.filter { $0.personID == person.id || paths.contains($0.path) }
            if !dates.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Upcoming").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    UpcomingDatesList(dates: dates, showPerson: false)
                }
                .padding([.horizontal, .bottom], 12)
            }
            Divider()
            if files.isEmpty {
                ContentUnavailableView("No documents yet", systemImage: "doc.text",
                                       description: Text("Documents the AI or you assign to \(person.name), and documents that mention their name or nicknames, appear here."))
            } else {
                List(files) { f in
                    Button { quickLook = f.url } label: { DocumentResultRow(result: SearchResult(file: f, snippet: "", score: 0)) }
                        .buttonStyle(.plain)
                        .onDrag { NSItemProvider(object: f.url as NSURL) }
                        .contextMenu {
                            Button("Open") { NSWorkspace.shared.open(f.url) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                        }
                }
            }
        }
        .quickLookPreview($quickLook, in: files.map(\.url))
        .sheet(isPresented: $showExport) { PersonExportSheet(person: person).environmentObject(model) }
        .task(id: person) {
            let index = model.index, p = person
            files = await Task.detached(priority: .userInitiated) {
                ((try? PersonDocuments.paths(for: p, index: index)) ?? []).compactMap { try? index.file(at: $0) }
            }.value
        }
    }
}
