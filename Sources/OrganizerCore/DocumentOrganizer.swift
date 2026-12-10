import Foundation

public struct DocumentSuggestion: Identifiable, Hashable, Sendable {
    public var id: String { file.path }
    public var file: IndexedFile
    public var suggestion: TopicSuggestion
    /// The folder the file will go to (starts as the AI's topic; the user can change it).
    public var chosenTopic: String
    public var approved: Bool
    /// Proposed new file name including extension (editable). Nil when the name is fine as it is.
    public var newName: String?
    /// The user accepted `newName`; it is applied in the same batch as the move.
    public var renameApproved: Bool
    /// Who the document is about (family profile id); the user can change it.
    public var chosenPersonID: Int64?
    /// How the person was found (rules, AI, user), shown as a hint.
    public var personSource: PersonSource

    public init(file: IndexedFile, suggestion: TopicSuggestion, chosenTopic: String, approved: Bool,
                newName: String? = nil, renameApproved: Bool = false, chosenPersonID: Int64? = nil,
                personSource: PersonSource = .none) {
        self.file = file
        self.suggestion = suggestion
        self.chosenTopic = chosenTopic
        self.approved = approved
        self.newName = newName
        self.renameApproved = renameApproved
        self.chosenPersonID = chosenPersonID
        self.personSource = personSource
    }

    public var needsUser: Bool { chosenTopic == Topics.needsYourCall }
    /// The name the file will have after approval.
    public var finalName: String {
        guard renameApproved, let n = newName, !n.trimmingCharacters(in: .whitespaces).isEmpty else { return file.name }
        return FileNames.sanitize(n, keepingExtensionOf: file.name)
    }

    /// Builds the row shown on the Documents screen from a stored analysis.
    public static func from(_ file: IndexedFile, analysis a: DocumentAnalysis) -> DocumentSuggestion {
        let s = a.suggestion
        let confident = s.confidence >= DocumentOrganizer.confidenceThreshold && s.topic != Topics.needsYourCall
        var newName: String?
        if FileNames.isMeaningless(file.name), let n = s.suggestedName {
            let clean = FileNames.sanitize(n, keepingExtensionOf: file.name)
            if clean != file.name { newName = clean }
        }
        return DocumentSuggestion(file: file, suggestion: s, chosenTopic: confident ? s.topic : Topics.needsYourCall,
                                  approved: confident, newName: newName, renameApproved: newName != nil,
                                  chosenPersonID: a.personID, personSource: a.personSource)
    }
}

public struct DocumentOrganizer: Sendable {
    public static let confidenceThreshold = 0.5

    public let classifier: any TopicClassifier
    public var topics: [String]
    /// Family profiles used to decide who each document is about.
    public var people: [FamilyProfile]
    public var peopleVersion: Int

    public init(classifier: any TopicClassifier, topics: [String] = Topics.defaults,
                people: [FamilyProfile] = [], peopleVersion: Int = 0) {
        self.classifier = classifier
        self.topics = topics
        self.people = people
        self.peopleVersion = peopleVersion
    }

    /// The keyword engine never guesses a person; only the AI engines are asked.
    var canAskAIForPerson: Bool { classifier.engineName != KeywordClassifier().engineName && !people.isEmpty }

    /// Rules first; the AI only when the rules are unsure (and only with an AI engine).
    func decidePerson(fileName: String, text: String, aiAnswer: String?) -> (Int64?, PersonSource) {
        guard !people.isEmpty else { return (nil, .none) }
        if case .person(let id, _) = PersonMatcher(people: people).decide(fileName: fileName, text: text) {
            return (id, .rules)
        }
        if let n = aiAnswer, let p = people.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
            return (p.id, .ai)
        }
        return (nil, .none)
    }

    func rulesAreSure(fileName: String, text: String) -> Bool {
        if case .person = PersonMatcher(people: people).decide(fileName: fileName, text: text) { return true }
        return false
    }

    /// Reads one document and asks the classifier for a topic and, when the file's name is
    /// meaningless, a better name. Never throws: a failure becomes "Needs your call".
    public func analyze(_ f: IndexedFile) async -> DocumentAnalysis {
        let text = DocumentText.extract(from: f.url)
        // Ask the AI about the person in the same call, but only when the rules cannot tell.
        let askPeople = canAskAIForPerson && !rulesAreSure(fileName: f.name, text: text) ? people : []
        var s = (try? await classifier.suggest(fileName: f.name, text: text, topics: topics, people: askPeople))
            ?? TopicSuggestion(topic: Topics.needsYourCall, summary: "Could not read this file", confidence: 0, engine: classifier.engineName)
        if FileNames.isMeaningless(f.name) {
            if s.suggestedName.map({ FileNames.isMeaningless($0) }) ?? true {
                // Keyword fallback: "<yyyy-MM-dd> <Topic> <first meaningful words>".
                let name = FileNames.documentName(date: f.modified, topic: s.topic, text: text, originalName: f.name)
                s.suggestedName = FileNames.isMeaningless(name) ? nil : (name as NSString).deletingPathExtension
            }
        } else {
            s.suggestedName = nil
        }
        let (personID, source) = decidePerson(fileName: f.name, text: text, aiAnswer: s.person)
        return DocumentAnalysis(path: f.path, fileModified: f.modified, suggestion: s,
                                personID: personID, personSource: source, peopleVersion: peopleVersion)
    }

    /// Decides the person again for a document already read (after family profiles changed).
    public func matchPerson(_ f: IndexedFile) async -> (Int64?, PersonSource) {
        let text = DocumentText.extract(from: f.url)
        var aiAnswer: String?
        if canAskAIForPerson && !rulesAreSure(fileName: f.name, text: text) {
            aiAnswer = (try? await classifier.suggest(fileName: f.name, text: text, topics: topics, people: people))?.person
        }
        return decidePerson(fileName: f.name, text: text, aiAnswer: aiAnswer)
    }

    /// Reads up to `limit` queued documents (new or changed since last read) and stores the
    /// results in the index. Returns how many were read; 0 means the queue is empty.
    /// Files already sitting in a topic folder under `libraryRoot` are recorded without asking the AI.
    public func analyzeQueued(index: FileIndex, limit: Int, libraryRoot: String? = nil,
                              isCancelled: (@Sendable () -> Bool)? = nil) async throws -> Int {
        let batch = try index.documentsNeedingAnalysis(limit: limit)
        var done = 0
        for f in batch {
            if isCancelled?() == true || Task.isCancelled { break }
            if index.skipIfInCloud(f) { continue }
            if isSorted(f, libraryRoot: libraryRoot) {
                let topic = ((f.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                try index.saveAnalysis(DocumentAnalysis(path: f.path, fileModified: f.modified, suggestion: TopicSuggestion(
                    topic: topic, summary: "Already in \(topic)", confidence: 1, engine: Self.alreadySortedEngine),
                    peopleVersion: peopleVersion))
            } else {
                try index.saveAnalysis(await analyze(f))
            }
            done += 1
        }
        if done > 0 || !batch.isEmpty { return done }

        // Then documents read before the family profiles last changed: match the person again.
        for f in try index.documentsNeedingPersonMatch(limit: limit) {
            if isCancelled?() == true || Task.isCancelled { break }
            let (id, source) = await matchPerson(f)
            try index.setPerson(id, source: source.rawValue, forDocument: f.path, version: peopleVersion)
            done += 1
        }
        return done
    }

    public static let alreadySortedEngine = "Already sorted"

    /// Reads each document and asks the classifier for a topic. Already-sorted files
    /// (those sitting directly in a topic folder under `libraryRoot`) are skipped.
    public func suggest(for docs: [IndexedFile], libraryRoot: String?,
                        progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [DocumentSuggestion] {
        let pending = docs.filter { !isSorted($0, libraryRoot: libraryRoot) }
        var out: [DocumentSuggestion] = []
        for (i, f) in pending.enumerated() {
            if Task.isCancelled { break }
            out.append(DocumentSuggestion.from(f, analysis: await analyze(f)))
            progress?(i + 1, pending.count)
        }
        return out
    }

    public func isSorted(_ f: IndexedFile, libraryRoot: String?) -> Bool {
        Self.isSorted(f, libraryRoot: libraryRoot, topics: topics)
    }

    /// True when the file sits directly in a topic folder under `libraryRoot`.
    public static func isSorted(_ f: IndexedFile, libraryRoot: String?, topics: [String]) -> Bool {
        guard let libraryRoot, f.path.hasPrefix(libraryRoot + "/") else { return false }
        // Library/<Topic>/file, Library/<Person>/<Topic>/file or Library/<Topic>/<Person>/file.
        let folders = String(f.path.dropFirst(libraryRoot.count + 1)).split(separator: "/").dropLast().map(String.init)
        return (1...2).contains(folders.count) && folders.contains(where: topics.contains)
    }

    /// Moves for the approved suggestions into `libraryRoot/<Topic>/<name>`, with the approved
    /// new name applied in the same move (so one undo restores both folder and name). A file
    /// with an approved new name but no approved topic is renamed where it is.
    ///
    /// `layout` adds a person folder level; `personNames` maps profile ids to names. With
    /// `tagInFinder`, moved files also get their topic and person as Finder tags.
    public static func plan(_ suggestions: [DocumentSuggestion], libraryRoot: String, layout: DocumentLayout = .topic,
                            personNames: [Int64: String] = [:], tagInFinder: Bool = false) -> [PlannedMove] {
        var taken = Set<String>()
        return suggestions.compactMap { s in
            let moving = s.approved && !s.needsUser
            let renaming = s.finalName != s.file.name
            guard moving || renaming else { return nil }
            let person = s.chosenPersonID.flatMap { personNames[$0] }
            let folder = moving ? (libraryRoot as NSString).appendingPathComponent(layout.folder(topic: s.chosenTopic, person: person))
                                : (s.file.path as NSString).deletingLastPathComponent
            let target = (folder as NSString).appendingPathComponent(s.finalName)
            var tags: [String] = []
            if tagInFinder && moving { tags = [s.chosenTopic] + (person.map { [$0] } ?? []) }
            guard target != s.file.path || !tags.isEmpty else { return nil }
            let dest = target == s.file.path ? target : FileMover.freePath(target, taken: taken)
            taken.insert(dest)
            return PlannedMove(from: s.file.path, to: dest, addTags: tags)
        }
    }

    /// Words from a file name worth remembering when the user corrects a topic,
    /// e.g. "HDFC_statement_Mar.pdf" -> ["hdfc", "statement"].
    public static func learnableKeywords(fromFileName name: String) -> [String] {
        let stop: Set<String> = ["final", "copy", "scan", "scanned", "document", "file", "new", "draft", "img",
                                 "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec", "page"]
        let stem = (name as NSString).deletingPathExtension.lowercased()
        return stem.split(whereSeparator: { !$0.isLetter }).map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) }
    }
}
