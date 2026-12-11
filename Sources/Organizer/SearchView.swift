import AppKit
import OrganizerCore
import QuickLook
import SwiftUI

/// One search field for photos and documents. Typed filter words (person:, place:, kind:, 2023…)
/// show as chips; the menus add them without typing.
struct SearchView: View {
    @EnvironmentObject var model: AppModel
    @State private var text = ""
    @State private var results = SearchResults()
    @State private var searching = false
    @State private var viewing: Int?
    @State private var quickLook: URL?
    @State private var asking = false
    /// The answer to a question, from the documents (Ask).
    @State private var docAnswer: (question: String, answer: AskAnswer)?
    @State private var answering = false
    @State private var applePhotos: [ApplePhotoAsset] = []
    @State private var showingApplePhotos = false
    @FocusState private var fieldFocused: Bool

    private var filters: SearchFilters { SearchQuery.parse(text) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .navigationTitle("Search")
        .task(id: text) {
            let f = filters
            if let d = docAnswer, d.question != text, !DocumentAsk.isQuestion(text) || text.isEmpty { docAnswer = nil }
            guard !f.isEmpty else { results = SearchResults(); applePhotos = []; return }
            searching = true
            try? await Task.sleep(nanoseconds: 220_000_000)  // wait for typing to pause
            if Task.isCancelled { return }
            let r = await model.runSearch(f)
            if !Task.isCancelled { results = r; applePhotos = model.searchApplePhotos(f); searching = false }
        }
        .onAppear { fieldFocused = true }
        .onChange(of: model.searchFocusRequest) { _, _ in fieldFocused = true }
        .onChange(of: model.searchOpenRequest, initial: true) { _, path in openRequested(path) }
        .quickLookPreview($quickLook, in: results.documents.map(\.file.url))
        .sheet(item: Binding(get: { viewing.map { ViewerIndex(i: $0) } }, set: { viewing = $0?.i })) { v in
            ViewerView(photos: results.photos.map(\.file), index: v.i, title: "Search: \(text)")
                .environmentObject(model).frame(minWidth: 860, minHeight: 560)
        }
    }

    struct ViewerIndex: Identifiable { let i: Int; var id: Int { i } }

    // MARK: Field and chips

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search photos and documents: beach, Max dog, Mom Hawaii 2023, Chase, blood test…", text: $text)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .onSubmit {
                        if DocumentAsk.isQuestion(text) { answerFromDocuments() }
                        if NaturalQuery.looksLikeQuestion(text) { ask() }
                        fieldFocused = true
                    }
                if searching || asking || answering { ProgressView().controlSize(.small) }
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                }
                SearchSettingsButton()
            }
            .padding(10)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
            if DocumentAsk.isQuestion(text) && !answering && docAnswer?.question != text {
                Button { answerFromDocuments() } label: {
                    Label("Answer from my documents", systemImage: "questionmark.bubble")
                }
                .buttonStyle(.link)
                .help("Finds the answer in your documents, on this Mac. Or press Return.")
            }
            if NaturalQuery.looksLikeQuestion(text) && !asking {
                Button { ask() } label: {
                    Label("Ask: \u{201C}\(text)\u{201D}", systemImage: "sparkles")
                }
                .buttonStyle(.link)
                .help("Turns your question into filters you can change (\(model.questionEngineName), on this Mac). Or press Return.")
            }
            chips
        }
        .padding(16)
    }

    /// Opens a file Spotlight handed over: photos in the viewer, documents in Quick Look.
    private func openRequested(_ path: String?) {
        guard let path else { return }
        model.searchOpenRequest = nil
        guard let f = try? model.index.file(at: path) else { return }
        text = "\"" + (f.name as NSString).deletingPathExtension + "\""
        let r = SearchResult(file: f, snippet: "", score: 1)
        if f.kind == .document {
            results = SearchResults(photos: [], documents: [r])
            quickLook = f.url
        } else {
            results = SearchResults(photos: [r], documents: [])
            viewing = 0
        }
    }

    private func ask() {
        let question = text
        asking = true
        Task {
            let f = await model.interpretQuestion(question)
            asking = false
            if text == question, !f.isEmpty { text = f.text }
        }
    }

    private var chips: some View {
        let f = filters
        return HStack(spacing: 6) {
            ForEach(Array(f.kinds).sorted { $0.rawValue < $1.rawValue }, id: \.self) { k in
                chip(kindLabel(k), "square.grid.2x2") { var g = f; g.kinds.remove(k); text = g.text }
            }
            ForEach(f.people, id: \.self) { p in chip(p, "person") { var g = f; g.people.removeAll { $0 == p }; text = g.text } }
            ForEach(f.places, id: \.self) { p in chip(p, "mappin") { var g = f; g.places.removeAll { $0 == p }; text = g.text } }
            ForEach(f.topics, id: \.self) { t in chip(t, "tag") { var g = f; g.topics.removeAll { $0 == t }; text = g.text } }
            if f.from != nil || f.to != nil {
                chip(dateLabel(f), "calendar") { var g = f; g.from = nil; g.to = nil; text = g.text }
            }
            Menu("Kind") {
                ForEach([FileKind.photo, .video, .document], id: \.self) { k in
                    Button(kindLabel(k)) { var g = f; g.kinds.insert(k); text = g.text }
                }
            }.fixedSize()
            Menu("Person") {
                ForEach(model.profiles.map(\.name).sorted(), id: \.self) { n in
                    Button(n) { var g = f; if !g.people.contains(n) { g.people.append(n) }; text = g.text }
                }
            }.fixedSize().disabled(model.profiles.isEmpty)
            Menu("Place") {
                ForEach(Array(Set(model.placeNames.values)).sorted(), id: \.self) { n in
                    Button(n) { var g = f; if !g.places.contains(n) { g.places.append(n) }; text = g.text }
                }
            }.fixedSize().disabled(model.placeNames.isEmpty)
            Menu("Year") {
                ForEach(years, id: \.self) { y in
                    Button(String(y)) { var g = f; g.setYears(y, y); text = g.text }
                }
            }.fixedSize()
            Menu("Topic") {
                ForEach(model.config.topics, id: \.self) { t in
                    Button(t) { var g = f; if !g.topics.contains(t) { g.topics.append(t) }; text = g.text }
                }
            }.fixedSize()
            Spacer()
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
    }

    private func chip(_ label: String, _ icon: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.caption)
            Text(label).font(.callout)
            Button(action: remove) { Image(systemName: "xmark").font(.caption2.bold()) }
                .buttonStyle(.plain).accessibilityLabel("Remove \(label)")
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.15), in: Capsule())
    }

    private var years: [Int] {
        let cal = Calendar.current
        let ys = Set((model.photos + model.documents).compactMap { cal.dateComponents([.year], from: $0.bestDate).year })
        return ys.sorted(by: >)
    }

    private func kindLabel(_ k: FileKind) -> String {
        switch k { case .photo: "Photos"; case .video: "Videos"; case .document: "Documents"; default: k.rawValue.capitalized }
    }

    private func dateLabel(_ f: SearchFilters) -> String {
        let cal = Calendar.current
        let a = f.from.flatMap { cal.dateComponents([.year], from: $0).year }
        let b = f.to.flatMap { cal.dateComponents([.year], from: $0).year }
        let wholeYears = f.from.map { cal.dateComponents([.month, .day], from: $0) == DateComponents(month: 1, day: 1) } ?? true
        if wholeYears, let a, let b { return a == b ? String(a) : "\(a)–\(b)" }
        let df = DateFormatter(); df.dateStyle = .medium
        return "\(f.from.map(df.string) ?? "…") – \(f.to.map(df.string) ?? "…")"
    }

    // MARK: Results

    @ViewBuilder private var content: some View {
        if let d = docAnswer {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    AnswerCard(question: d.question, answer: d.answer)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.35)))
                    if !results.photos.isEmpty { photoSection }
                    if !results.documents.isEmpty { documentSection }
                }
                .padding(16)
            }
        } else if filters.isEmpty {
            emptyState
        } else if results.isEmpty && applePhotos.isEmpty && !searching {
            ContentUnavailableView.search(text: text)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if !results.photos.isEmpty { photoSection }
                    if !results.documents.isEmpty { documentSection }
                    if !applePhotos.isEmpty { applePhotosSection }
                }
                .padding(16)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 40)).foregroundStyle(.tertiary)
            Text("Search everything by what's in it").font(.title3)
            Text("Things in photos (dog, beach, cake), text in photos and documents, people, places and dates.\nTry: \"Max dog\", \"Mom Hawaii 2023\", \"Chase\", \"blood test\", person:Emily kind:documents")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            let q = model.queue
            if q.pendingPhotoContent + q.pendingDocumentText + q.pendingSearch > 0 {
                Text("Still reading: \(q.pendingDocumentText.formatted()) documents and \(q.pendingPhotoContent.formatted()) photos. Results get better as this finishes.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var photoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Photos & videos", results.photos.count)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 200), spacing: 6)], spacing: 6) {
                ForEach(Array(results.photos.prefix(400).enumerated()), id: \.element.id) { i, r in
                    Button { viewing = i } label: {
                        Thumbnail(file: r.file)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(alignment: .bottomLeading) {
                                if !r.snippet.isEmpty {
                                    Text(SearchHighlight.attributed(r.snippet))
                                        .font(.caption2).lineLimit(1)
                                        .padding(.horizontal, 4).padding(.vertical, 2)
                                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 3))
                                        .padding(4)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(r.file.name)
                    .onDrag { NSItemProvider(object: r.file.url as NSURL) }
                    .contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.file.url]) }
                    }
                }
            }
        }
    }

    private func answerFromDocuments() {
        let q = text
        answering = true
        Task {
            let a = await model.ask(q)
            docAnswer = (q, a)
            answering = false
        }
    }

    private var applePhotosSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("In Apple Photos", applePhotos.count)
                Spacer()
                if applePhotos.count > 24 { Button("Show All") { showingApplePhotos = true }.buttonStyle(.borderless) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 200), spacing: 6)], spacing: 6) {
                ForEach(applePhotos.prefix(24)) { a in
                    ApplePhotoThumbnail(asset: a, size: 130)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .onTapGesture(count: 2) { ApplePhotosLibrary.openInPhotos(a.id) }
                        .contextMenu { Button("Open in Photos") { ApplePhotosLibrary.openInPhotos(a.id) } }
                }
            }
        }
        .sheet(isPresented: $showingApplePhotos) { ApplePhotosSheet(title: "Search: \(text)", assets: applePhotos) }
    }

    private var documentSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Documents", results.documents.count)
            ForEach(results.documents.prefix(300)) { r in
                Button { quickLook = r.file.url } label: { DocumentResultRow(result: r) }
                    .buttonStyle(.plain)
                    .onDrag { NSItemProvider(object: r.file.url as NSURL) }
                    .contextMenu {
                        Button("Quick Look") { quickLook = r.file.url }
                        Button("Open") { NSWorkspace.shared.open(r.file.url) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.file.url]) }
                    }
                Divider()
            }
        }
    }

    private func sectionTitle(_ s: String, _ n: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(s).font(.headline)
            Text(n.formatted()).foregroundStyle(.secondary)
        }
    }
}

struct DocumentResultRow: View {
    let result: SearchResult

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: result.file.path))
                .resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(result.file.name).font(.body.weight(.medium)).lineLimit(1)
                    if result.file.inCloud {
                        Image(systemName: "icloud").foregroundStyle(.secondary)
                            .help("In iCloud: not on your Mac, so its text was not read")
                    }
                }
                if !result.snippet.isEmpty {
                    Text(SearchHighlight.attributed(result.snippet)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(((result.file.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(result.file.bestDate, format: .dateTime.day().month().year()).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// Turns a snippet with match markers into bold, tinted text.
enum SearchHighlight {
    static func attributed(_ snippet: String) -> AttributedString {
        var out = AttributedString()
        var bold = false
        var cur = ""
        func flush() {
            guard !cur.isEmpty else { return }
            var a = AttributedString(cur.replacingOccurrences(of: "\n", with: " "))
            if bold { a.inlinePresentationIntent = .stronglyEmphasized; a.foregroundColor = .accentColor }
            out += a
            cur = ""
        }
        for ch in snippet {
            if String(ch) == SearchStore.markOpen { flush(); bold = true }
            else if String(ch) == SearchStore.markClose { flush(); bold = false }
            else { cur.append(ch) }
        }
        flush()
        return out
    }
}

/// Opens Settings > AI & Search (left-out folders, Spotlight).
struct SearchSettingsButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            UserDefaults.standard.set(SettingsTab.aiSearch.rawValue, forKey: "settingsTab")
            openSettings()
        } label: { Image(systemName: "slider.horizontal.3") }
            .buttonStyle(.borderless)
            .help("Search settings: folders left out, Spotlight")
            .accessibilityLabel("Search settings")
    }
}
