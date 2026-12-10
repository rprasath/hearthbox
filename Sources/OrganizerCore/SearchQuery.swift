import Foundation

/// What the user searches for: free words plus filters. Filters can be typed as tokens
/// (`person:Arjun`, `place:Goa`, `year:2023`, `year:2020-2023`, `kind:photo`, `topic:Tax`,
/// `from:2023-01-01`, `to:2023-12-31`) or picked as chips; both end up here.
public struct SearchFilters: Equatable, Sendable, Codable {
    public var words: [String] = []
    public var people: [String] = []
    public var places: [String] = []
    public var topics: [String] = []
    public var kinds: Set<FileKind> = []
    /// Inclusive date range (by the photo's capture date or the file's date).
    public var from: Date?
    public var to: Date?

    public init(words: [String] = [], people: [String] = [], places: [String] = [], topics: [String] = [],
                kinds: Set<FileKind> = [], from: Date? = nil, to: Date? = nil) {
        self.words = words; self.people = people; self.places = places; self.topics = topics
        self.kinds = kinds; self.from = from; self.to = to
    }

    public var isEmpty: Bool {
        words.isEmpty && people.isEmpty && places.isEmpty && topics.isEmpty && kinds.isEmpty && from == nil && to == nil
    }

    /// Words plus every filter as text, for showing or editing the query again.
    public var text: String {
        var parts = words
        func quoted(_ s: String) -> String { s.contains(" ") ? "\"\(s)\"" : s }
        parts += people.map { "person:" + quoted($0) }
        parts += places.map { "place:" + quoted($0) }
        parts += topics.map { "topic:" + quoted($0) }
        parts += kinds.map(\.rawValue).sorted().map { "kind:" + $0 }
        if let years = wholeYears() {
            parts.append(years.0 == years.1 ? String(years.0) : "\(years.0)-\(years.1)")
        } else {
            let df = SearchQuery.dayFormatter
            if let from { parts.append("from:" + df.string(from: from)) }
            if let to { parts.append("to:" + df.string(from: to)) }
        }
        return parts.joined(separator: " ")
    }

    /// The years when the range is exactly whole calendar years (as `setYears` makes it).
    public func wholeYears(calendar: Calendar = .current) -> (Int, Int)? {
        guard let from, let to else { return nil }
        let a = calendar.component(.year, from: from), b = calendar.component(.year, from: to)
        var check = self
        check.setYears(a, b, calendar: calendar)
        return check.from == from && check.to == to ? (a, b) : nil
    }

    /// Sets the range to whole calendar years.
    public mutating func setYears(_ first: Int, _ last: Int, calendar: Calendar = .current) {
        from = calendar.date(from: DateComponents(year: min(first, last), month: 1, day: 1))
        to = calendar.date(from: DateComponents(year: max(first, last), month: 12, day: 31, hour: 23, minute: 59, second: 59))
    }
}

public enum SearchQuery {
    static let dayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    /// Splits typed text into words and filter tokens. Quotes keep phrases together
    /// (`person:"Amma Raj"`, `"blood test"`).
    public static func parse(_ text: String, calendar: Calendar = .current) -> SearchFilters {
        var f = SearchFilters()
        for token in tokens(text) {
            guard let colon = token.firstIndex(of: ":"), colon != token.startIndex else {
                // A bare year or year range ("2023", "2019-2021") filters by date.
                let years = token.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
                if (1...2).contains(years.count), token.allSatisfy({ $0.isNumber || $0 == "-" }),
                   let a = years.first ?? nil, let b = years.last ?? nil,
                   token.split(separator: "-").allSatisfy({ $0.count == 4 }),
                   (1900...2200).contains(a), (a...2200).contains(b) {
                    f.setYears(a, b, calendar: calendar)
                } else {
                    f.words.append(token)
                }
                continue
            }
            let key = token[..<colon].lowercased()
            let value = String(token[token.index(after: colon)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard !value.isEmpty else { continue }
            switch key {
            case "person", "people", "who": f.people.append(value)
            case "place", "where", "in": f.places.append(value)
            case "topic": f.topics.append(value)
            case "kind", "type", "is":
                switch value.lowercased() {
                case "photo", "photos", "picture", "pictures": f.kinds.insert(.photo)
                case "video", "videos": f.kinds.insert(.video)
                case "document", "documents", "doc", "docs", "file", "files": f.kinds.insert(.document)
                default: f.words.append(token)
                }
            case "year", "years":
                let parts = value.split(separator: "-").compactMap { Int($0) }
                if let a = parts.first, (1900...2200).contains(a) { f.setYears(a, parts.last ?? a, calendar: calendar) }
                else { f.words.append(token) }
            case "from", "after":
                if let d = date(value, calendar: calendar, end: false) { f.from = d } else { f.words.append(token) }
            case "to", "before", "until":
                if let d = date(value, calendar: calendar, end: true) { f.to = d } else { f.words.append(token) }
            default:
                f.words.append(token)  // "10:30", "https://…"
            }
        }
        return f
    }

    /// "2023", "2023-05", "2023-05-14": the start (or end) of that year, month or day.
    static func date(_ s: String, calendar: Calendar, end: Bool) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard let y = p.first, (1900...2200).contains(y) else { return nil }
        let start = DateComponents(year: y, month: p.count > 1 ? p[1] : 1, day: p.count > 2 ? p[2] : 1)
        guard let d = calendar.date(from: start) else { return nil }
        guard end else { return d }
        let unit: Calendar.Component = p.count > 2 ? .day : p.count > 1 ? .month : .year
        return calendar.date(byAdding: unit, value: 1, to: d)?.addingTimeInterval(-1)
    }

    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQuotes = false
        for ch in text {
            if ch == "\"" { inQuotes.toggle(); cur.append(ch); continue }
            if ch.isWhitespace && !inQuotes {
                if !cur.isEmpty { out.append(cur); cur = "" }
            } else { cur.append(ch) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out.map { t in
            // A whole quoted phrase keeps its quotes (phrase search); stray quotes go.
            t.hasPrefix("\"") && t.hasSuffix("\"") && t.count > 1 && !t.dropFirst().dropLast().contains("\"") ? t
                : (t.contains(":") ? t : t.replacingOccurrences(of: "\"", with: ""))
        }.filter { !$0.isEmpty }
    }

    /// The FTS5 MATCH expression for the words, people, places and topics (all must match), or nil
    /// when there is nothing to match on. Every word matches as a prefix ("beach" finds "beaches").
    public static func ftsExpression(_ f: SearchFilters) -> String? {
        var parts: [String] = []
        for w in f.words {
            if w.hasPrefix("\"") && w.hasSuffix("\"") && w.count > 2 {
                let phrase = terms(String(w.dropFirst().dropLast()))
                if !phrase.isEmpty { parts.append("\"" + phrase.joined(separator: " ") + "\"") }
            } else {
                parts += terms(w).map { "\"\($0)\"*" }
            }
        }
        func column(_ name: String, _ values: [String]) {
            for v in values {
                let t = terms(v)
                guard !t.isEmpty else { continue }
                parts.append("\(name) : (" + t.map { "\"\($0)\"*" }.joined(separator: " ") + ")")
            }
        }
        column("people", f.people)
        column("places", f.places)
        column("topic", f.topics)
        return parts.isEmpty ? nil : parts.joined(separator: " AND ")
    }

    /// Lowercased word pieces the way FTS5's unicode61 tokenizer splits them; anything else (quotes,
    /// operators, punctuation) is dropped so user text can never break the MATCH syntax.
    public static func terms(_ s: String) -> [String] {
        s.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}
