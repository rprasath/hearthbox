import Foundation

/// What the user's family, places and topics are called, so a question can be read against them.
public struct QuestionContext: Sendable {
    public var people: [String]
    public var places: [String]
    public var topics: [String]
    public var today: Date
    public init(people: [String] = [], places: [String] = [], topics: [String] = [], today: Date = Date()) {
        self.people = people; self.places = places; self.topics = topics; self.today = today
    }
}

/// A question read into parts. Every field is optional; anything not recognised is dropped.
public struct QuestionReading: Equatable, Sendable {
    public var keywords: [String]
    public var people: [String]
    public var place: String?
    public var topic: String?
    /// "photo", "video", "document" or empty.
    public var kind: String?
    /// "2023", "2023-05" or "2023-05-14".
    public var from: String?
    public var to: String?
    public init(keywords: [String] = [], people: [String] = [], place: String? = nil, topic: String? = nil,
                kind: String? = nil, from: String? = nil, to: String? = nil) {
        self.keywords = keywords; self.people = people; self.place = place; self.topic = topic
        self.kind = kind; self.from = from; self.to = to
    }
}

/// Reads a plain-English question ("photos of Arjun at the beach last year").
public protocol QuestionInterpreting: Sendable {
    var engineName: String { get }
    func read(_ question: String, context: QuestionContext) async throws -> QuestionReading
}

public enum NaturalQuery {
    /// Typed text that reads like a sentence rather than search words.
    public static func looksLikeQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.contains(":") else { return false }
        let words = t.split(separator: " ")
        let starters = ["show", "find", "where", "when", "which", "what", "photos", "pictures", "videos", "documents",
                        "all", "my", "the", "any", "get", "list"]
        return words.count >= 4 || (words.count >= 2 && starters.contains(String(words[0]))) || t.hasSuffix("?")
    }

    static let stopwords: Set<String> = [
        "a", "an", "the", "of", "with", "at", "in", "on", "for", "from", "to", "and", "or", "by", "me", "my", "our",
        "show", "find", "get", "list", "all", "any", "some", "where", "when", "which", "what", "is", "are", "was",
        "were", "there", "that", "this", "those", "these", "please", "can", "you", "i", "we", "taken", "took", "had",
        "have", "has", "do", "did", "about", "during", "it", "its", "us", "near", "around", "pics", "pic",
    ]

    /// Turns a reading into search filters, keeping only names, places and topics that exist.
    public static func filters(from r: QuestionReading, context: QuestionContext, calendar: Calendar = .current) -> SearchFilters {
        var f = SearchFilters()
        func known(_ value: String?, in list: [String]) -> String? {
            guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            return list.first { $0.caseInsensitiveCompare(v) == .orderedSame }
                ?? list.first { $0.lowercased().split(separator: " ").first.map(String.init) == v.lowercased() }
        }
        for p in r.people { if let n = known(p, in: context.people), !f.people.contains(n) { f.people.append(n) } }
        if let place = known(r.place, in: context.places) { f.places = [place] }
        else if let place = r.place?.trimmingCharacters(in: .whitespaces), !place.isEmpty { f.words.append(place) }
        if let t = known(r.topic, in: context.topics) { f.topics = [t] }
        switch r.kind?.lowercased() {
        case "photo", "photos", "picture", "pictures", "image", "images": f.kinds = [.photo]
        case "video", "videos": f.kinds = [.video]
        case "document", "documents", "doc", "docs", "file", "files", "pdf": f.kinds = [.document]
        default: break
        }
        f.from = r.from.flatMap { SearchQuery.date($0, calendar: calendar, end: false) }
        f.to = (r.to ?? r.from).flatMap { SearchQuery.date($0, calendar: calendar, end: true) }
        let used = Set((f.people + f.places + f.topics).flatMap { SearchQuery.terms($0) })
        for k in r.keywords {
            for w in SearchQuery.terms(k) where !stopwords.contains(w) && !used.contains(w) && !f.words.contains(w) {
                f.words.append(w)
            }
        }
        return f
    }

    /// Without Apple Intelligence: the same reading from simple rules. Known names, places and
    /// topics become filters; "photos"/"videos"/"documents", years and "last year"/"this year" too.
    public static func ruleReading(_ question: String, context: QuestionContext, calendar: Calendar = .current) -> QuestionReading {
        var r = QuestionReading()
        var text = " " + question.lowercased().replacingOccurrences(of: "?", with: " ") + " "
        func take(_ names: [String]) -> [String] {
            var found: [String] = []
            for n in names.sorted(by: { $0.count > $1.count }) {
                for candidate in [n.lowercased(), n.lowercased().split(separator: " ").first.map(String.init) ?? ""]
                where candidate.count >= 2 && text.contains(" \(candidate) ") {
                    found.append(n)
                    text = text.replacingOccurrences(of: " \(candidate) ", with: " ")
                    break
                }
            }
            return found
        }
        r.people = take(context.people)
        r.place = take(context.places).first
        r.topic = take(context.topics).first
        let year = calendar.component(.year, from: context.today)
        if text.contains(" last year ") { r.from = String(year - 1); text = text.replacingOccurrences(of: " last year ", with: " ") }
        if text.contains(" this year ") { r.from = String(year); text = text.replacingOccurrences(of: " this year ", with: " ") }
        // "last summer", "this winter": summer is April to August (both Indian and European summers),
        // winter is December to February.
        for (season, start, months) in [("summer", 4, 5), ("winter", 12, 3), ("monsoon", 6, 4)] {
            for (prefix, back) in [("last", 1), ("this", 0)] where text.contains(" \(prefix) \(season) ") {
                var y = year - back
                if back == 1 && season == "summer" && calendar.component(.month, from: context.today) > 8 { y = year }
                if back == 1 && season == "winter" { y = year - 1 }
                let first = String(format: "%04d-%02d", y, start)
                let endMonth = (start + months - 2) % 12 + 1
                let endYear = start + months - 1 > 12 ? y + 1 : y
                r.from = first
                r.to = String(format: "%04d-%02d", endYear, endMonth)
                text = text.replacingOccurrences(of: " \(prefix) \(season) ", with: " ")
            }
        }
        // A month name, with a year after it or the most recent one.
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                      "october", "november", "december"]
        var words: [String] = []
        let tokens = text.split(separator: " ").map(String.init)
        for (i, w) in tokens.enumerated() where r.from == nil {
            guard let m = months.firstIndex(where: { $0 == w || ($0.hasPrefix(w) && w.count >= 3 && w != "mar" && w != "may") || $0 == w }) else { continue }
            let next = i + 1 < tokens.count ? Int(tokens[i + 1]) : nil
            let y = next.flatMap { (1900...2200).contains($0) ? $0 : nil }
                ?? (m + 1 <= calendar.component(.month, from: context.today) ? year : year - 1)
            r.from = String(format: "%04d-%02d", y, m + 1)
            text = text.replacingOccurrences(of: " \(w) ", with: " ")
            if let next, (1900...2200).contains(next) { text = text.replacingOccurrences(of: " \(next) ", with: " ") }
            break
        }
        for w in text.split(separator: " ").map(String.init) {
            if let y = Int(w), w.count == 4, (1900...2200).contains(y) {
                if r.from == nil { r.from = w } else { r.to = w }
                continue
            }
            switch w {
            case "photo", "photos", "picture", "pictures", "pics", "images": r.kind = r.kind ?? "photo"
            case "video", "videos", "clips": r.kind = "video"
            case "document", "documents", "docs", "files", "pdf", "pdfs", "papers": r.kind = "document"
            default: words.append(w)
            }
        }
        r.keywords = words
        return r
    }

    /// Reads a question with the given engine, falling back to the rules when it fails.
    public static func interpret(_ question: String, engine: (any QuestionInterpreting)?, context: QuestionContext,
                                 calendar: Calendar = .current) async -> SearchFilters {
        let rules = ruleReading(question, context: context, calendar: calendar)
        if let engine, let r = try? await engine.read(question, context: context) {
            let f = filters(from: checked(r, question: question, rules: rules), context: context, calendar: calendar)
            if !f.isEmpty { return f }
        }
        return filters(from: rules, context: context, calendar: calendar)
    }

    /// Small models add things the question never said (another family member, a topic, today's
    /// date). Keep only what the question mentions; dates come from the rules, which are exact.
    static func checked(_ r: QuestionReading, question: String, rules: QuestionReading) -> QuestionReading {
        let words = Set(SearchQuery.terms(question))
        func mentioned(_ name: String) -> Bool {
            let t = SearchQuery.terms(name)
            return !t.isEmpty && (t.allSatisfy(words.contains) || words.contains(t[0]))
        }
        var out = r
        out.people = r.people.filter(mentioned)
        for p in rules.people where !out.people.contains(where: { $0.caseInsensitiveCompare(p) == .orderedSame }) { out.people.append(p) }
        if let p = r.place, !mentioned(p) { out.place = rules.place }
        if let t = r.topic, !mentioned(t) { out.topic = rules.topic }
        if out.kind != nil, rules.kind == nil { out.kind = nil }
        if rules.kind != nil { out.kind = rules.kind }
        out.from = rules.from
        out.to = rules.to
        if rules.from == nil, let from = r.from, let to = r.to ?? r.from, mentionsTime(words) { out.from = from; out.to = to }
        out.keywords = r.keywords.filter { k in SearchQuery.terms(k).allSatisfy(words.contains) }
        return out
    }

    static let timeWords: Set<String> = ["summer", "winter", "spring", "autumn", "monsoon", "diwali", "christmas",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november",
        "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "yesterday", "week", "month", "ago", "birthday"]

    static func mentionsTime(_ words: Set<String>) -> Bool { !words.isDisjoint(with: timeWords)
    }
}

#if canImport(FoundationModels) && compiler(>=6.2) && !NO_APPLE_INTELLIGENCE
import FoundationModels

@available(macOS 26.0, *)
@Generable
struct GeneratedSearch {
    @Guide(description: "Things to look for in the photos or the text of documents, as single lowercase words, e.g. ['dog', 'beach'] or ['hdfc', 'statement']. Leave out names, places, dates and words like photo or document.")
    var keywords: [String]
    @Guide(description: "Family members the question is about, copied exactly from the list of family names. Empty if none.")
    var people: [String]
    @Guide(description: "A place name from the list of places, or another town or country named in the question. Empty if none.")
    var place: String
    @Guide(description: "One topic copied exactly from the list of topics if the question is about documents of that kind. Empty if none.")
    var topic: String
    @Guide(description: "'photo', 'video' or 'document' if the question asks for that kind of file, otherwise empty.")
    var kind: String
    @Guide(description: "Start of the time asked about as yyyy, yyyy-MM or yyyy-MM-dd, using today's date for words like 'last summer'. Empty if no time is given.")
    var from: String
    @Guide(description: "End of the time asked about as yyyy, yyyy-MM or yyyy-MM-dd. Empty if the same as the start or no time is given.")
    var to: String
}

/// Reads questions with Apple's on-device model (Apple Intelligence). Private and offline.
@available(macOS 26.0, *)
public struct AppleIntelligenceQuestionInterpreter: QuestionInterpreting {
    public let engineName = "Apple Intelligence"
    public init() {}

    public static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    public func read(_ question: String, context: QuestionContext) async throws -> QuestionReading {
        let session = LanguageModelSession(instructions: """
            You turn a question about someone's family photos and documents into search filters. \
            Use only names, places and topics from the lists when they match. Never make up dates.
            """)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let prompt = """
            Today: \(df.string(from: context.today))
            Family names: \(context.people.isEmpty ? "(none)" : context.people.joined(separator: ", "))
            Places: \(context.places.isEmpty ? "(none)" : context.places.prefix(200).joined(separator: ", "))
            Topics: \(context.topics.joined(separator: ", "))
            Question: \(question)
            """
        let a = try await session.respond(to: prompt, generating: GeneratedSearch.self).content
        func opt(_ s: String) -> String? { let t = s.trimmingCharacters(in: .whitespaces); return t.isEmpty ? nil : t }
        return QuestionReading(keywords: a.keywords, people: a.people, place: opt(a.place), topic: opt(a.topic),
                               kind: opt(a.kind), from: opt(a.from), to: opt(a.to))
    }
}
#endif

public enum QuestionInterpreters {
    /// Apple Intelligence when this Mac has it; nil means the rules are used.
    public static func best() -> (any QuestionInterpreting)? {
        #if canImport(FoundationModels) && compiler(>=6.2) && !NO_APPLE_INTELLIGENCE
        if #available(macOS 26.0, *), AppleIntelligenceQuestionInterpreter.isAvailable { return AppleIntelligenceQuestionInterpreter() }
        #endif
        return nil
    }
}
