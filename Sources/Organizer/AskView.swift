import AppKit
import OrganizerCore
import QuickLook
import SwiftUI

extension AppModel {
    /// Answers a question from the documents. Retrieval reads the index; the answer comes from
    /// Apple Intelligence on this Mac when it is available, else from the best passage. Nothing leaves the Mac.
    func ask(_ question: String) async -> AskAnswer {
        let index = self.index, people = profiles, topics = config.topics, review = config.reviewPrefixes
        let found = await Task.detached(priority: .userInitiated) {
            try? DocumentAsk.retrieve(question, index: index, people: people, topics: topics, excludedPrefixes: review)
        }.value
        guard let (query, passages) = found, !passages.isEmpty else {
            return AskAnswer(text: "I couldn't find that in your documents.", passages: [], engine: "")
        }
        if let ai = DocumentAnswerers.best(), let text = try? await ai.answer(question, passages: passages), !text.isEmpty {
            return AskAnswer(text: DocumentAsk.maskIDs(text), passages: passages, engine: ai.engineName)
        }
        let line = DocumentAsk.extractiveAnswer(query, passages: passages) ?? "These passages match best."
        return AskAnswer(text: line, passages: passages, engine: "Best matching passage")
    }
}

/// Documents > Ask: a question in, an answer with its sources out.
struct AskView: View {
    @EnvironmentObject var model: AppModel
    @State private var question = ""
    @State private var asked = ""
    @State private var answer: AskAnswer?
    @State private var working = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "questionmark.bubble").foregroundStyle(.secondary)
                TextField("Ask your documents, e.g. When does my passport expire?", text: $question)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .onSubmit { run() }
                if working { ProgressView().controlSize(.small) }
                Button("Ask") { run() }.disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let answer {
                        AnswerCard(question: asked, answer: answer)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Ask about anything in your documents.").font(.headline)
                            Text("Hearthbox finds the passages that answer it in your own files and answers on this Mac\(DocumentAnswerers.best() != nil ? " with Apple Intelligence" : ""). Nothing is sent anywhere, and ID numbers stay masked.")
                                .foregroundStyle(.secondary)
                            ForEach(["When does my passport expire?", "How much is the health insurance premium?",
                                     "Which bank is my home loan with?", "When is the car insurance due?"], id: \.self) { s in
                                Button(s) { question = s; run() }.buttonStyle(.link)
                            }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle("Ask")
        .onAppear { focused = true }
    }

    private func run() {
        let q = question.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        working = true
        Task {
            let a = await model.ask(q)
            asked = q
            answer = a
            working = false
        }
    }
}

/// The answer, the documents it came from (chips) and the passages with matches highlighted.
struct AnswerCard: View {
    let question: String
    let answer: AskAnswer
    @State private var quickLook: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question).font(.callout).foregroundStyle(.secondary)
            Text(answer.text).font(.title3).textSelection(.enabled)
            if !answer.engine.isEmpty {
                Text(answer.engine == "Apple Intelligence" ? "Answered on this Mac by Apple Intelligence from these documents:"
                                                         : "From the passage that matches best (Apple Intelligence isn't available on this Mac):")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !answer.sources.isEmpty {
                FlowChips(paths: answer.sources) { quickLook = URL(fileURLWithPath: $0) }
            }
            ForEach(Array(answer.passages.enumerated()), id: \.element.id) { i, p in
                VStack(alignment: .leading, spacing: 4) {
                    Button { quickLook = URL(fileURLWithPath: p.path) } label: {
                        Label("[\(i + 1)] \(p.name)", systemImage: "doc.text").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.link)
                    Text(SearchHighlight.attributed(p.text)).font(.callout).textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                .onDrag { NSItemProvider(object: URL(fileURLWithPath: p.path) as NSURL) }
            }
        }
        .quickLookPreview($quickLook, in: answer.sources.map { URL(fileURLWithPath: $0) })
    }
}

/// Clickable document chips.
struct FlowChips: View {
    let paths: [String]
    let open: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(paths.prefix(6), id: \.self) { p in
                Button { open(p) } label: {
                    Label((p as NSString).lastPathComponent, systemImage: "doc")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
                }
                .buttonStyle(ChipStyle(on: false))
                .help(p)
                .contextMenu {
                    Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                }
            }
        }
    }
}
