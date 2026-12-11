import Foundation

public struct TopicSuggestion: Sendable, Hashable {
    public var topic: String
    /// One line on what the document is, shown in the "What the AI read" column.
    public var summary: String
    /// 0...1. Below `DocumentOrganizer.confidenceThreshold` the file waits for the user.
    public var confidence: Double
    /// Which engine produced it, e.g. "Apple Intelligence" or "Keywords".
    public var engine: String
    /// A clearer file name (without extension), e.g. "2024-03 HDFC Bank Statement". Only set when
    /// the current name is meaningless.
    public var suggestedName: String?
    /// The family member the AI thinks the document is about (a profile name), if it was asked.
    public var person: String?

    public init(topic: String, summary: String, confidence: Double, engine: String, suggestedName: String? = nil,
                person: String? = nil) {
        self.topic = topic
        self.summary = summary
        self.confidence = confidence
        self.engine = engine
        self.suggestedName = suggestedName
        self.person = person
    }
}

/// Where a document's person came from.
public enum PersonSource: String, Sendable {
    case rules, ai, user, none
}

/// The stored result of the AI reading one document.
public struct DocumentAnalysis: Sendable, Hashable {
    public var path: String
    /// The file's modified date when it was read; if the file changes it is read again.
    public var fileModified: Date
    public var suggestion: TopicSuggestion
    public var analyzedAt: Date
    /// The family member this document is about, if any.
    public var personID: Int64?
    public var personSource: PersonSource
    /// `FileIndex.peopleVersion` when the person was decided.
    public var peopleVersion: Int

    public init(path: String, fileModified: Date, suggestion: TopicSuggestion, analyzedAt: Date = Date(),
                personID: Int64? = nil, personSource: PersonSource = .none, peopleVersion: Int = 0) {
        self.path = path
        self.fileModified = fileModified
        self.suggestion = suggestion
        self.analyzedAt = analyzedAt
        self.personID = personID
        self.personSource = personSource
        self.peopleVersion = peopleVersion
    }
}

/// Anything that can suggest a topic folder for a document. Apple's on-device model is the
/// default; a downloadable open-source model (e.g. via MLX) can be added later by
/// implementing this protocol, without touching the rest of the app.
public protocol TopicClassifier: Sendable {
    var engineName: String { get }
    func suggest(fileName: String, text: String, topics: [String]) async throws -> TopicSuggestion
    /// Same, and when `people` is not empty also picks who the document is about (a name from
    /// `people`, or nil). Engines without that ability ignore `people`.
    func suggest(fileName: String, text: String, topics: [String], people: [FamilyProfile]) async throws -> TopicSuggestion
}

extension TopicClassifier {
    public func suggest(fileName: String, text: String, topics: [String], people: [FamilyProfile]) async throws -> TopicSuggestion {
        try await suggest(fileName: fileName, text: text, topics: topics)
    }
}

public enum Topics {
    public static let needsYourCall = "Needs your call"
    public static let defaults = [
        "Finance", "Tax", "Medical", "Insurance", "Work", "Education", "Travel",
        "Home & Utilities", "ID & Certificates", "Receipts & Purchases", "Personal"
    ]

    /// Maps a free-text answer onto the closest allowed topic (case- and punctuation-insensitive).
    public static func match(_ answer: String, in topics: [String]) -> String? {
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let a = norm(answer)
        if let exact = topics.first(where: { norm($0) == a }) { return exact }
        return topics.first(where: { !a.isEmpty && (norm($0).contains(a) || a.contains(norm($0))) })
    }
}

/// Fast, private fallback that works on every Mac: scores topics by keywords in the
/// file name and text, plus anything the user taught it by changing a suggestion.
public struct KeywordClassifier: TopicClassifier {
    public let engineName = "Keywords"
    public var learned: [String: String]

    public init(learned: [String: String] = [:]) { self.learned = learned }

    static let keywords: [String: [String]] = [
        "Finance": ["bank", "statement", "account", "loan", "emi", "credit card", "mutual fund", "invoice", "salary slip", "payslip", "investment", "dividend", "upi"],
        "Tax": ["tax", "form16", "form 16", "itr", "26as", "gst", "pan", "w-2", "1099", "assessment year", "tds"],
        "Medical": ["hospital", "clinic", "prescription", "lab report", "blood", "diagnosis", "patient", "doctor", "pharmacy", "medical", "scan report"],
        "Insurance": ["insurance", "policy", "premium", "claim", "insured", "nominee"],
        "Work": ["resume", "cv", "offer letter", "appraisal", "project", "proposal", "meeting", "employee", "contract", "client"],
        "Education": ["certificate of completion", "marksheet", "transcript", "university", "college", "school", "course", "semester", "degree"],
        "Travel": ["boarding pass", "e-ticket", "flight", "pnr", "itinerary", "hotel", "booking", "visa", "train", "airlines"],
        "Home & Utilities": ["electricity", "water bill", "gas", "rent", "lease", "maintenance", "broadband", "internet bill", "property", "society"],
        "ID & Certificates": ["passport", "aadhaar", "driving licence", "driver license", "driver's license", "social security card",
                              "national insurance", "social insurance", "health card", "medicare card", "national id", "residence permit", "green card", "voter", "birth certificate", "marriage certificate", "id card"],
        "Receipts & Purchases": ["receipt", "order", "warranty", "amazon", "flipkart", "purchase", "bill of sale", "delivered"],
    ]

    public func suggest(fileName: String, text: String, topics: [String]) async throws -> TopicSuggestion {
        let name = fileName.lowercased()
        let body = text.lowercased()

        for (word, topic) in learned where name.contains(word) && topics.contains(topic) {
            return TopicSuggestion(topic: topic, summary: Self.summary(text, fileName: fileName), confidence: 0.9, engine: engineName)
        }

        var scores: [String: Double] = [:]
        for (topic, words) in Self.keywords where topics.contains(topic) {
            for w in words {
                if name.contains(w) { scores[topic, default: 0] += 3 }
                if body.contains(w) { scores[topic, default: 0] += 1 }
            }
        }
        let ranked = scores.sorted { $0.value > $1.value }
        guard let best = ranked.first, best.value > 0 else {
            return TopicSuggestion(topic: Topics.needsYourCall, summary: Self.summary(text, fileName: fileName), confidence: 0, engine: engineName)
        }
        let second = ranked.dropFirst().first?.value ?? 0
        // Confident when the winner is clearly ahead and has some weight.
        let confidence = min(1, (best.value - second) / 4 + min(best.value, 6) / 12)
        return TopicSuggestion(topic: best.key, summary: Self.summary(text, fileName: fileName), confidence: confidence, engine: engineName)
    }

    static func summary(_ text: String, fileName: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "No readable text; sorted by file name" }
        return t.count > 90 ? String(t.prefix(90)) + "…" : t
    }
}
