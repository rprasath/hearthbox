import Foundation

/// A piece of a document that answers (part of) a question.
public struct AskPassage: Identifiable, Hashable, Sendable {
    public var id: String { "\(path)#\(offset)" }
    public var path: String
    public var offset: Int
    /// The passage with ID numbers masked and matched words between SearchStore.markOpen/markClose.
    public var text: String
    public var score: Double
    public var name: String { (path as NSString).lastPathComponent }
}

/// What a question asks, read without AI: words to look for, people, a topic, years, the kind of answer.
public struct AskQuery: Equatable, Sendable {
    public enum Want: String, Sendable { case date, amount, name, number, any }
    public var terms: [String] = []
    public var people: [String] = []
    public var topic: String?
    public var from: Date?
    public var to: Date?
    public var want: Want = .any
}

/// The answer shown under the question.
public struct AskAnswer: Equatable, Sendable {
    /// One line: from Apple Intelligence, or a date/amount/name lifted from the best passage.
    public var text: String
    /// The passages it is based on (the chips link to their documents).
    public var passages: [AskPassage]
    public var engine: String
    public init(text: String, passages: [AskPassage], engine: String) {
        self.text = text; self.passages = passages; self.engine = engine
    }
    public var sources: [String] { var seen = Set<String>(); return passages.map(\.path).filter { seen.insert($0).inserted } }
}

/// "Ask your documents": find passages with the search index (BM25), then answer from them.
/// Everything stays on the Mac.
public enum DocumentAsk {
    static let stopwords: Set<String> = NaturalQuery.stopwords.union([
        "how", "much", "many", "who", "whom", "whose", "why", "does", "will", "would", "should", "could", "be", "been",
        "next", "last", "due", "pay", "paid", "need", "tell", "give", "please", "doc", "docs", "document", "documents",
        "file", "files", "number", "date", "amount", "his", "her", "their", "your", "mine", "expire", "expires",
        "expiry", "expiring", "renew", "renewal",
    ])
    /// Words that name the answer, not the document: kept for passage scoring, not for finding documents.
    static let answerWords: Set<String> = ["expire", "expires", "expiry", "expiring", "expiration", "renew", "renewal",
                                           "due", "valid", "validity", "until", "premium", "amount", "total", "number",
                                           "warranty", "payable", "balance", "fee", "fees", "salary"]

    public static func isQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.contains(":"), t.split(separator: " ").count >= 3 else { return false }
        let starters = ["when", "what", "whats", "what's", "how", "who", "which", "where", "is", "are", "does", "do", "did",
                        "can", "should", "will"]
        return t.hasSuffix("?") || starters.contains(String(t.split(separator: " ")[0]))
    }

    /// Reads a question: names of family members (and their nicknames), a topic, years and what kind of answer is wanted.
    public static func parse(_ question: String, people: [FamilyProfile] = [], topics: [String] = [],
                             calendar: Calendar = .current) -> AskQuery {
        var q = AskQuery()
        let lower = question.lowercased()
        if lower.hasPrefix("when") || lower.contains("what date") || lower.contains("expire") || lower.contains("expiry")
            || lower.contains("valid until") || lower.contains("due date") || lower.contains("renew") {
            q.want = .date
        } else if lower.contains("how much") || lower.contains("amount") || lower.contains("premium") || lower.contains("cost")
                    || lower.contains("price") || lower.contains("total") || lower.contains("salary") {
            q.want = .amount
        } else if lower.hasPrefix("who") || lower.contains("which bank") || lower.contains("which company") {
            q.want = .name
        } else if lower.contains("number") {
            q.want = .number
        }
        var words = SearchQuery.terms(question)
        // People: a profile's name or nickname, matched as whole words.
        for p in people {
            let names = [p.name] + p.aliases
            for n in names where !n.isEmpty {
                let nt = SearchQuery.terms(n)
                guard !nt.isEmpty else { continue }
                if let first = nt.first, words.contains(first) || words.contains(first + "s") {
                    if !q.people.contains(p.name) { q.people.append(p.name) }
                    words.removeAll { nt.contains($0) || $0 == first + "s" }
                }
            }
        }
        for t in topics where words.contains(t.lowercased()) { q.topic = t; words.removeAll { $0 == t.lowercased() } }
        let years = words.compactMap { Int($0) }.filter { (1900...2100).contains($0) }
        if let lo = years.min(), let hi = years.max() {
            q.from = calendar.date(from: DateComponents(year: lo, month: 1, day: 1))
            q.to = calendar.date(from: DateComponents(year: hi + 1, month: 1, day: 1)).map { $0.addingTimeInterval(-1) }
            words.removeAll { Int($0).map { (1900...2100).contains($0) } ?? false }
        }
        q.terms = words.filter { !stopwords.contains($0) && $0.count >= 2 }
        // "expire" etc. help pick the passage, so they stay as terms when nothing else is left.
        let extra = SearchQuery.terms(question).filter { answerWords.contains($0) }
        for e in extra where !q.terms.contains(e) { q.terms.append(e) }
        return q
    }

    /// The FTS5 expression: any of the words (BM25 ranks documents with more of them higher).
    static func ftsExpression(_ q: AskQuery) -> String? {
        let finding = q.terms.filter { !answerWords.contains($0) }
        let terms = finding.isEmpty ? q.terms : finding
        guard !terms.isEmpty || q.topic != nil else { return nil }
        var parts: [String] = []
        if !terms.isEmpty { parts.append("(" + terms.map { "\"\($0)\"*" }.joined(separator: " OR ") + ")") }
        if let t = q.topic, !SearchQuery.terms(t).isEmpty {
            parts.append("topic : (" + SearchQuery.terms(t).map { "\"\($0)\"*" }.joined(separator: " ") + ")")
        }
        return parts.joined(separator: " AND ")
    }

    /// Documents for the question, best first. `limitTo` keeps only those paths (a person's documents).
    public static func documents(_ q: AskQuery, index: FileIndex, limitTo: Set<String>? = nil, limit: Int = 12) throws -> [String] {
        var conditions = ["s.kind = 'document'"]
        var params: [Any?] = []
        if let from = q.from { conditions.append("s.date >= ?"); params.append(from) }
        if let to = q.to { conditions.append("s.date <= ?"); params.append(to) }
        var paths: [String] = []
        if let match = ftsExpression(q) {
            let rows = try index.db.query("""
                SELECT s.path FROM search_fts JOIN search_items s ON s.id = search_fts.rowid
                WHERE search_fts MATCH ? AND \(conditions.joined(separator: " AND "))
                ORDER BY bm25(search_fts, \(SearchStore.weights)) LIMIT ?
                """, [match] + params + [limit * 10])
            paths = rows.compactMap { $0.string("path") }
        }
        if let limitTo {
            let inSet = paths.filter { limitTo.contains($0) }
            // A person's documents that the words missed still get looked at.
            paths = inSet + limitTo.sorted().filter { !inSet.contains($0) }
        }
        return Array(paths.prefix(limit))
    }

    /// Splits text into passages of about `size` characters at sentence or line ends.
    static func passages(of text: String, size: Int = 420) -> [(offset: Int, text: String)] {
        var out: [(Int, String)] = []
        var start = text.startIndex
        while start < text.endIndex {
            var end = text.index(start, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
            if end < text.endIndex {
                let window = text[start..<end]
                if let cut = window.lastIndex(where: { $0 == "." || $0 == "\n" }), text.distance(from: start, to: cut) > size / 3 {
                    end = text.index(after: cut)
                }
            }
            let piece = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { out.append((text.distance(from: text.startIndex, to: start), piece)) }
            start = end
        }
        return out
    }

    /// How well a passage matches: each term found counts, rarer-looking (longer) terms more;
    /// all terms close together count extra.
    static func score(_ passage: String, terms: [String]) -> Double {
        let words = SearchQuery.terms(passage)
        var s = 0.0
        var found = 0
        for t in terms {
            let n = words.filter { $0.hasPrefix(t) }.count
            if n > 0 { found += 1; s += (1 + log(Double(n))) * (1 + Double(min(t.count, 10)) / 10) }
        }
        if found > 1 { s *= 1 + Double(found) / Double(max(terms.count, 1)) }
        return s
    }

    /// ID numbers are shown as their last 4 characters, as everywhere in Hearthbox.
    public static func maskIDs(_ text: String) -> String {
        var out = text
        for (kind, pattern) in EntityExtractor.patterns where kind == .id {
            guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let ns = out as NSString
            for m in re.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
                let r = m.numberOfRanges > 1 ? m.range(at: 1) : m.range
                out = (out as NSString).replacingCharacters(in: r, with: EntityExtractor.maskedID(ns.substring(with: r)))
            }
        }
        return out
    }

    /// Puts match marks around the words that match a term.
    static func highlight(_ text: String, terms: [String]) -> String {
        guard !terms.isEmpty else { return text }
        var out = ""
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            let lw = word.lowercased()
            out += terms.contains(where: { lw.hasPrefix($0) }) ? SearchStore.markOpen + word + SearchStore.markClose : word
            word = ""
        }
        for ch in text {
            if ch.isLetter || ch.isNumber { word.append(ch) } else { flush(); out.append(ch) }
        }
        flush()
        return out
    }

    /// The best passages across documents (at most two per document), masked and highlighted.
    public static func bestPassages(_ q: AskQuery, texts: [(path: String, text: String)], limit: Int = 6) -> [AskPassage] {
        var all: [AskPassage] = []
        for (rank, doc) in texts.enumerated() {
            let docBoost = 1 + 0.5 / Double(rank + 1)  // BM25 order of the documents counts a little
            let scored = passages(of: doc.text).map { p in
                AskPassage(path: doc.path, offset: p.offset, text: p.text, score: score(p.text, terms: q.terms) * docBoost)
            }.filter { $0.score > 0 }.sorted { $0.score > $1.score }
            all += scored.prefix(2)
        }
        return all.sorted { $0.score > $1.score }.prefix(limit).map { p in
            var p = p
            p.text = highlight(maskIDs(p.text), terms: q.terms)
            return p
        }
    }

    /// Strips the match marks.
    public static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: SearchStore.markOpen, with: "").replacingOccurrences(of: SearchStore.markClose, with: "")
    }

    /// Without Apple Intelligence: the value the question asks for (a date, an amount, a name)
    /// nearest to the matched words in the best passage, or that passage's best sentence.
    public static func extractiveAnswer(_ q: AskQuery, passages: [AskPassage]) -> String? {
        guard let best = passages.first else { return nil }
        for p in passages.prefix(3) {
            let text = plain(p.text)
            if let v = nearestValue(in: text, want: q.want, terms: q.terms) { return "\(v) (\(p.name))" }
        }
        // The sentence with the most matched words.
        let text = plain(best.text)
        let sentences = text.split(whereSeparator: { $0 == "." || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }
        let top = sentences.max { score($0, terms: q.terms) < score($1, terms: q.terms) } ?? text
        let line = top.count > 200 ? String(top.prefix(200)) + "…" : top
        return line.isEmpty ? nil : "\(line) (\(best.name))"
    }

    /// The date / amount / name in `text` closest to the query terms.
    static func nearestValue(in text: String, want: AskQuery.Want, terms: [String]) -> String? {
        guard want != .any else { return nil }
        let ns = text as NSString
        var candidates: [(range: NSRange, value: String)] = []
        switch want {
        case .date:
            if let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
                for m in d.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    let s = ns.substring(with: m.range)
                    // A bare time or weekday is not a date anyone asks for.
                    if s.rangeOfCharacter(from: .decimalDigits) != nil && s.count >= 6 { candidates.append((m.range, s)) }
                }
            }
        case .amount, .name, .number:
            let kinds: Set<DocumentEntity.Kind> = want == .amount ? [.amount] : want == .number ? [.id] : [.organization, .person]
            if want == .name {
                for e in EntityExtractor.names(text) where kinds.contains(e.kind) {
                    let r = ns.range(of: e.value)
                    if r.location != NSNotFound { candidates.append((r, e.value)) }
                }
            } else {
                for (kind, pattern) in EntityExtractor.patterns where kinds.contains(kind) {
                    guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
                    for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                        let r = m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range
                        let v = ns.substring(with: r)
                        candidates.append((r, kind == .id ? EntityExtractor.maskedID(v) : v))
                    }
                }
            }
        case .any: break
        }
        guard !candidates.isEmpty else { return nil }
        // Where the query words are. Words that name the answer ("expiry", "premium") are the best
        // anchors; stems let "expire" find "expiry".
        let lower = text.lowercased() as NSString
        func positions(_ terms: [String]) -> [Int] {
            var out: [Int] = []
            for t in terms {
                let stem = String(t.prefix(5))
                var r = lower.range(of: stem)
                while r.location != NSNotFound {
                    out.append(r.location + r.length)
                    let next = r.location + r.length
                    r = lower.range(of: stem, range: NSRange(location: next, length: lower.length - next))
                }
            }
            return out
        }
        var anchors = positions(terms.filter { answerWords.contains($0) })
        if anchors.isEmpty { anchors = positions(terms) }
        if anchors.isEmpty { return candidates.first?.value.trimmingCharacters(in: .whitespaces) }
        // Values usually follow their label ("Date of expiry 11/03/2028"): one before counts double.
        func distance(_ c: (range: NSRange, value: String)) -> Int {
            anchors.map { a in c.range.location >= a ? c.range.location - a : 2 * (a - c.range.location) }.min()!
        }
        return candidates.min { distance($0) < distance($1) }?.value.trimmingCharacters(in: .whitespaces)
    }

    /// Finds passages for a question. Off the main thread; the index is only read.
    public static func retrieve(_ question: String, index: FileIndex, people: [FamilyProfile], topics: [String],
                                excludedPrefixes: [String] = []) throws -> (AskQuery, [AskPassage]) {
        let q = parse(question, people: people, topics: topics)
        var limitTo: Set<String>?
        for name in q.people {
            guard let p = people.first(where: { $0.name == name }) else { continue }
            let paths = Set(try PersonDocuments.paths(for: p, index: index, limit: 300))
            limitTo = limitTo.map { $0.intersection(paths) } ?? paths
        }
        let docs = try documents(q, index: index, limitTo: limitTo).filter { p in !excludedPrefixes.contains { p.hasPrefix($0) } }
        let stored = try DocumentTextStore(index: index).stored(paths: docs)
        let texts = docs.compactMap { p -> (String, String)? in stored[p].map { (p, $0.text) } }
        return (q, bestPassages(q, texts: texts))
    }
}

/// Answers from passages with an on-device model.
public protocol DocumentAnswering: Sendable {
    var engineName: String { get }
    func answer(_ question: String, passages: [AskPassage]) async throws -> String
}

#if canImport(FoundationModels) && compiler(>=6.2) && !NO_APPLE_INTELLIGENCE
import FoundationModels

@available(macOS 26.0, *)
public struct AppleIntelligenceAnswerer: DocumentAnswering {
    public let engineName = "Apple Intelligence"
    public init() {}

    public func answer(_ question: String, passages: [AskPassage]) async throws -> String {
        let session = LanguageModelSession(instructions: """
            You answer questions about a family's own documents using only the numbered excerpts given. \
            Answer in one or two short sentences and name the excerpt numbers you used, like [1]. \
            If the excerpts don't contain the answer, say you couldn't find it. Never guess. \
            ID numbers are masked (••••1234); never try to complete them.
            """)
        let excerpts = passages.enumerated().map { i, p in "[\(i + 1)] \(p.name): \(DocumentAsk.plain(p.text))" }.joined(separator: "\n\n")
        return try await session.respond(to: "Excerpts:\n\(excerpts)\n\nQuestion: \(question)").content
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif

public enum DocumentAnswerers {
    /// Apple Intelligence when this Mac has it; nil means the extractive answer is used.
    public static func best() -> (any DocumentAnswering)? {
        #if canImport(FoundationModels) && compiler(>=6.2) && !NO_APPLE_INTELLIGENCE
        if #available(macOS 26.0, *), AppleIntelligenceQuestionInterpreter.isAvailable { return AppleIntelligenceAnswerer() }
        #endif
        return nil
    }
}
