import Foundation

// MARK: Schema version 8

extension FileIndex {
    /// Version 8: important dates read from documents (expiry, renewal, due, valid until, warranty).
    func migrateToVersion8() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS important_dates (
                path TEXT NOT NULL, kind TEXT NOT NULL, date REAL NOT NULL, context TEXT NOT NULL DEFAULT '',
                person_id INTEGER, dismissed INTEGER NOT NULL DEFAULT 0, reminder TEXT,
                notified INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (path, kind, date))
            """)
        try db.execute("CREATE INDEX IF NOT EXISTS important_dates_date ON important_dates(date)")
        // Which documents were looked at, and the text version (doc_text.analyzed) they were read from.
        try db.execute("CREATE TABLE IF NOT EXISTS important_dates_scanned (path TEXT PRIMARY KEY, analyzed REAL NOT NULL)")
        try migrateBackupPlus()
    }
}

/// A date that matters, found in a document.
public struct ImportantDate: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable, Codable {
        case expiry, validUntil = "valid_until", renewal, due, warranty
        public var label: String {
            switch self {
            case .expiry: return "Expires"
            case .validUntil: return "Valid until"
            case .renewal: return "Renewal"
            case .due: return "Due"
            case .warranty: return "Warranty ends"
            }
        }
        public var symbol: String {
            switch self {
            case .expiry, .validUntil: return "calendar.badge.exclamationmark"
            case .renewal: return "arrow.triangle.2.circlepath"
            case .due: return "indianrupeesign.circle"
            case .warranty: return "checkmark.shield"
            }
        }
    }

    public var id: String { "\(path)|\(kind.rawValue)|\(Int(date.timeIntervalSince1970))" }
    public var path: String
    public var kind: Kind
    public var date: Date
    /// The words around the date (ID numbers masked).
    public var context: String
    public var personID: Int64?
    public var dismissed = false
    /// The Reminders item added for it, if any.
    public var reminder: String?
    /// Notices sent: 1 = 30 days before, 2 = 7 days before.
    public var notified = 0
    public var name: String { (path as NSString).lastPathComponent }

    public init(path: String, kind: Kind, date: Date, context: String = "", personID: Int64? = nil) {
        self.path = path; self.kind = kind; self.date = date; self.context = context; self.personID = personID
    }

    /// Whole days from `now` to the date (negative when past).
    public func daysLeft(now: Date = Date(), calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    }

    /// "in 12 days", "tomorrow", "today", "3 days ago".
    public func relative(now: Date = Date(), calendar: Calendar = .current) -> String {
        let d = daysLeft(now: now, calendar: calendar)
        switch d {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        case 2...: return "in \(d) days"
        default: return "\(-d) days ago"
        }
    }
}

/// Finds renewal, expiry, due, valid-until and warranty dates in document text by the words next to them.
public enum ImportantDateExtractor {
    struct Found { var range: NSRange; var date: Date }

    static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    static let monthPattern = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"

    /// Keywords, longest first within a kind. `nil` marks words that say the date is something else
    /// (issued, born, bought); the keyword nearest the date decides.
    static let keywords: [(String, ImportantDate.Kind?)] = [
        ("date of expiry", .expiry), ("expiry date", .expiry), ("expiration date", .expiry), ("expiration", .expiry),
        ("expiry", .expiry), ("expires on", .expiry), ("expires", .expiry), ("expire", .expiry), ("exp date", .expiry),
        ("exp.", .expiry), ("valid until", .validUntil), ("valid till", .validUntil), ("valid upto", .validUntil),
        ("valid up to", .validUntil), ("valid thru", .validUntil), ("valid through", .validUntil), ("validity", .validUntil),
        ("renewal date", .renewal), ("renewal due", .renewal), ("next renewal", .renewal), ("renew by", .renewal),
        ("renew before", .renewal), ("renewal", .renewal), ("due date", .due), ("payment due", .due), ("due on", .due),
        ("due by", .due), ("pay by", .due), ("payable by", .due), ("payable on", .due), ("pay before", .due),
        ("last date", .due), ("due", .due), ("warranty until", .warranty), ("warranty till", .warranty),
        ("warranty expires", .warranty), ("warranty valid", .warranty), ("warranty end", .warranty),
        ("warranty", .warranty),
        ("issue", nil), ("issued", nil), ("birth", nil), ("dob", nil), ("purchase", nil), ("invoice date", nil),
        ("bill date", nil), ("statement date", nil), ("dated", nil), ("from", nil), ("start", nil), ("commencement", nil),
        ("inception", nil), ("registration date", nil), ("date of registration", nil), ("printed", nil), ("generated", nil),
        ("joining", nil), ("since", nil), ("last payment", nil), ("paid on", nil), ("received", nil),
    ]

    /// Whether 03/04/2025 is 3 April (most of the world, India) or March 4 (US): from the Mac's region.
    public static var dayFirstByDefault: Bool {
        let f = DateFormatter.dateFormat(fromTemplate: "ddMMyyyy", options: 0, locale: .current) ?? "dd/MM/yyyy"
        return (f.range(of: "d")?.lowerBound ?? f.startIndex) < (f.range(of: "M")?.lowerBound ?? f.endIndex)
    }

    /// All the dates written in the text, in order.
    static func dates(in text: String, dayFirst: Bool, calendar: Calendar) -> [Found] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var found: [Found] = []
        func make(_ y: Int, _ m: Int, _ d: Int) -> Date? {
            guard (1990...2100).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
            let c = DateComponents(year: y, month: m, day: d, hour: 12)
            guard let date = calendar.date(from: c), calendar.component(.day, from: date) == d else { return nil }
            return date
        }
        func month(_ s: String) -> Int? { months.firstIndex(of: String(s.lowercased().prefix(3))).map { $0 + 1 } }
        func each(_ pattern: String, _ build: ([String]) -> Date?) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            for m in re.matches(in: text, range: all) {
                let groups = (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
                guard !found.contains(where: { NSIntersectionRange($0.range, m.range).length > 0 }), let d = build(groups) else { continue }
                found.append(Found(range: m.range, date: d))
            }
        }
        each("\\b((?:19|20)\\d{2})-(\\d{1,2})-(\\d{1,2})\\b") { g in make(Int(g[0])!, Int(g[1])!, Int(g[2])!) }
        each("\\b(\\d{1,2})[/.-](\\d{1,2})[/.-]((?:19|20)\\d{2})\\b") { g in
            let a = Int(g[0])!, b = Int(g[1])!, y = Int(g[2])!
            if a > 12 { return make(y, b, a) }
            if b > 12 { return make(y, a, b) }
            return dayFirst ? make(y, b, a) : make(y, a, b)
        }
        each("\\b(\\d{1,2})(?:st|nd|rd|th)?[ -](?:of )?(\(monthPattern))[a-z]*\\.?[ ,-]+((?:19|20)\\d{2})\\b") { g in
            month(g[1]).flatMap { make(Int(g[2])!, $0, Int(g[0])!) }
        }
        each("\\b(\(monthPattern))[a-z]*\\.? (\\d{1,2})(?:st|nd|rd|th)?,? ((?:19|20)\\d{2})\\b") { g in
            month(g[0]).flatMap { make(Int(g[2])!, $0, Int(g[1])!) }
        }
        // "06/2027", "June 2027": the end of that month (cards, registrations).
        each("\\b(\\d{1,2})/((?:19|20)\\d{2})\\b") { g in
            guard let m = Int(g[0]), let y = Int(g[1]), let first = make(y, m, 1) else { return nil }
            return calendar.date(byAdding: DateComponents(month: 1, day: -1), to: first)
        }
        each("\\b(\(monthPattern))[a-z]*,? ((?:19|20)\\d{2})\\b") { g in
            guard let m = month(g[0]), let first = make(Int(g[1])!, m, 1) else { return nil }
            return calendar.date(byAdding: DateComponents(month: 1, day: -1), to: first)
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    /// The keyword nearest before the date (within `context`), as a kind or nil for "not important".
    static func kind(before context: String) -> (kind: ImportantDate.Kind?, found: Bool) {
        let c = context.lowercased() as NSString
        var best: (end: Int, length: Int, kind: ImportantDate.Kind?)?
        for (word, kind) in keywords {
            let r = c.range(of: word, options: .backwards)
            guard r.location != NSNotFound else { continue }
            // Whole words only ("due" is not "dues"... but "due:" is fine).
            let after = r.location + r.length
            if after < c.length, let ch = Unicode.Scalar(c.character(at: after)), CharacterSet.letters.contains(ch) { continue }
            if r.location > 0, let ch = Unicode.Scalar(c.character(at: r.location - 1)), CharacterSet.letters.contains(ch) { continue }
            if best == nil || after > best!.end || (after == best!.end && r.length > best!.length) {
                best = (after, r.length, kind)
            }
        }
        return best.map { ($0.kind, true) } ?? (nil, false)
    }

    /// Whether a document writes 03/04/2025 day first: a date like 25/03 or 03/25 elsewhere in it
    /// settles it; Indian, British and European documents (₹, Rs, Aadhaar, PAN, £, €) are day first;
    /// otherwise the Mac's region decides.
    public static func documentIsDayFirst(_ text: String, fallback: Bool) -> Bool {
        guard let re = try? NSRegularExpression(pattern: "\\b(\\d{1,2})[/.-](\\d{1,2})[/.-](?:19|20)\\d{2}\\b") else { return fallback }
        let ns = text as NSString
        var dayFirstVotes = 0, monthFirstVotes = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(200) {
            let a = Int(ns.substring(with: m.range(at: 1))) ?? 0, b = Int(ns.substring(with: m.range(at: 2))) ?? 0
            if a > 12 && b <= 12 { dayFirstVotes += 1 }
            if b > 12 && a <= 12 { monthFirstVotes += 1 }
        }
        if dayFirstVotes != monthFirstVotes { return dayFirstVotes > monthFirstVotes }
        let lower = text.lowercased()
        let dayFirstHints = ["₹", " rs.", " rs ", "inr", "india", "aadhaar", "aadhar", "income tax department", "£", "€", "gst"]
        if dayFirstHints.contains(where: lower.contains) { return true }
        return fallback
    }

    public static func extract(_ text: String, dayFirst: Bool = dayFirstByDefault, calendar: Calendar = .current) -> [(kind: ImportantDate.Kind, date: Date, context: String)] {
        let ns = text as NSString
        let found = dates(in: text, dayFirst: documentIsDayFirst(text, fallback: dayFirst), calendar: calendar)
        var out: [(ImportantDate.Kind, Date, String)] = []
        func add(_ kind: ImportantDate.Kind, _ date: Date, around r: NSRange) {
            let day = calendar.startOfDay(for: date)
            guard !out.contains(where: { calendar.startOfDay(for: $0.1) == day }) else { return }
            let start = max(0, r.location - 60), end = min(ns.length, r.location + r.length + 20)
            let snippet = ns.substring(with: NSRange(location: start, length: end - start))
                .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            out.append((kind, date, DocumentAsk.maskIDs(snippet)))
        }
        var purchase: Date?
        for (i, f) in found.enumerated() {
            let prevEnd = i > 0 ? found[i - 1].range.location + found[i - 1].range.length : 0
            let start = max(prevEnd, f.range.location - 80)
            let context = ns.substring(with: NSRange(location: start, length: f.range.location - start))
            let (kind, hasWord) = Self.kind(before: context)
            if let kind { add(kind, f.date, around: f.range); continue }
            let lower = context.lowercased()
            if hasWord, lower.contains("purchase") || lower.contains("invoice date") || lower.contains("bill date") {
                purchase = purchase ?? f.date
            }
            // "Policy period: 01/04/2024 to 31/03/2025": the second date is when it ends.
            let between = lower.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if i > 0, ["to", "till", "until", "upto", "-", "–", ""].contains(between) || between == "to the" {
                let before = ns.substring(with: NSRange(location: max(0, found[i - 1].range.location - 80),
                                                        length: min(80, found[i - 1].range.location))).lowercased()
                if ["period", "valid", "cover", "policy", "insurance", "term", "tenure", "from"].contains(where: before.contains),
                   !(between.isEmpty && !before.contains("period") && !before.contains("valid")) {
                    add(before.contains("valid") ? .validUntil : .expiry, f.date, around: f.range)
                }
            }
        }
        // "2 year warranty" + a purchase or invoice date: the warranty end.
        if let purchase, !out.contains(where: { $0.0 == .warranty }),
           let re = try? NSRegularExpression(pattern: "(?:warranty[^.\\n]{0,40}?\\b(\\d{1,2}|one|two|three|five)\\s*(years?|yrs?|months?))|(?:\\b(\\d{1,2}|one|two|three|five)[ -](years?|yrs?|months?)\\s+(?:\\w+\\s+)?warranty)",
                                         options: [.caseInsensitive]),
           let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            let numberRange = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 3)
            let unitRange = m.range(at: 2).location != NSNotFound ? m.range(at: 2) : m.range(at: 4)
            let words = ["one": 1, "two": 2, "three": 3, "five": 5]
            let raw = ns.substring(with: numberRange).lowercased()
            if let n = Int(raw) ?? words[raw] {
                let months = ns.substring(with: unitRange).lowercased().hasPrefix("m") ? n : n * 12
                if let end = calendar.date(byAdding: .month, value: months, to: purchase) {
                    add(.warranty, end, around: m.range)
                }
            }
        }
        return out.map { (kind: $0.0, date: $0.1, context: $0.2) }
    }
}

/// Saved important dates.
public struct ImportantDateStore: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }
    var db: SQLiteDatabase { index.db }

    /// Documents whose text was read (or read again) since their dates were looked for.
    public func pendingCount() throws -> Int {
        Int(try db.query("""
            SELECT COUNT(*) AS n FROM doc_text t LEFT JOIN important_dates_scanned s ON s.path = t.path
            WHERE s.path IS NULL OR s.analyzed != t.analyzed
            """).first?.int("n") ?? 0)
    }

    /// Looks for dates in up to `limit` documents. Returns how many were looked at.
    @discardableResult
    public func step(limit: Int, dayFirst: Bool = ImportantDateExtractor.dayFirstByDefault, calendar: Calendar = .current) throws -> Int {
        let rows = try db.query("""
            SELECT t.path, t.text, t.analyzed, a.person_id FROM doc_text t
            LEFT JOIN important_dates_scanned s ON s.path = t.path
            LEFT JOIN doc_analysis a ON a.path = t.path
            WHERE s.path IS NULL OR s.analyzed != t.analyzed LIMIT ?
            """, [limit])
        for r in rows {
            guard let path = r.string("path") else { continue }
            let found = ImportantDateExtractor.extract(r.string("text") ?? "", dayFirst: dayFirst, calendar: calendar)
            try save(path: path, found: found, personID: r.int("person_id"))
            try db.execute("INSERT OR REPLACE INTO important_dates_scanned (path, analyzed) VALUES (?,?)",
                           [path, r.double("analyzed") ?? 0])
        }
        return rows.count
    }

    /// Replaces a document's dates, keeping what you did with ones still there (dismissed, reminder, notices).
    public func save(path: String, found: [(kind: ImportantDate.Kind, date: Date, context: String)], personID: Int64?) throws {
        let keep = Set(found.map { "\($0.kind.rawValue)|\($0.date.timeIntervalSince1970)" })
        for r in try db.query("SELECT kind, date FROM important_dates WHERE path=?", [path]) {
            let key = "\(r.string("kind") ?? "")|\(r.double("date") ?? 0)"
            if !keep.contains(key) { try db.execute("DELETE FROM important_dates WHERE path=? AND kind=? AND date=?", [path, r.string("kind"), r.double("date")]) }
        }
        for f in found {
            try db.execute("""
                INSERT INTO important_dates (path, kind, date, context, person_id) VALUES (?,?,?,?,?)
                ON CONFLICT(path, kind, date) DO UPDATE SET context=excluded.context, person_id=excluded.person_id
                """, [path, f.kind.rawValue, f.date.timeIntervalSince1970, f.context, personID])
        }
    }

    static func decode(_ r: SQLRow) -> ImportantDate? {
        guard let p = r.string("path"), let k = ImportantDate.Kind(rawValue: r.string("kind") ?? ""), let d = r.double("date") else { return nil }
        var x = ImportantDate(path: p, kind: k, date: Date(timeIntervalSince1970: d), context: r.string("context") ?? "",
                              personID: r.int("person_id"))
        x.dismissed = (r.int("dismissed") ?? 0) != 0
        x.reminder = r.string("reminder")
        x.notified = Int(r.int("notified") ?? 0)
        return x
    }

    /// Dates from `pastDays` ago to `days` ahead that are not dismissed, soonest first. The same
    /// date in copies of a document (same name) shows once. Files in `excluded` folders are left out.
    public func upcoming(days: Int = 120, pastDays: Int = 30, now: Date = Date(), paths: Set<String>? = nil,
                         excluded: [String] = []) throws -> [ImportantDate] {
        let from = now.addingTimeInterval(-Double(pastDays) * 86_400).timeIntervalSince1970
        let to = now.addingTimeInterval(Double(days) * 86_400).timeIntervalSince1970
        let rows = try db.query("""
            SELECT d.* FROM important_dates d JOIN files f ON f.path = d.path
            WHERE d.dismissed = 0 AND d.date >= ? AND d.date <= ? ORDER BY d.date
            """, [from, to])
        var seen = Set<String>()
        return rows.compactMap(Self.decode).filter { d in
            if let paths, !paths.contains(d.path) { return false }
            if excluded.contains(where: { d.path.hasPrefix($0) }) { return false }
            return seen.insert("\(d.kind.rawValue)|\(Int(d.date.timeIntervalSince1970 / 86_400))|\(d.name.lowercased())").inserted
        }
    }

    public func all(for path: String) throws -> [ImportantDate] {
        try db.query("SELECT * FROM important_dates WHERE path=? ORDER BY date", [path]).compactMap(Self.decode)
    }

    public func setDismissed(_ d: ImportantDate, _ on: Bool = true) throws {
        try db.execute("UPDATE important_dates SET dismissed=? WHERE path=? AND kind=? AND date=?",
                       [on ? 1 : 0, d.path, d.kind.rawValue, d.date.timeIntervalSince1970])
    }

    public func setReminder(_ d: ImportantDate, id: String?) throws {
        try db.execute("UPDATE important_dates SET reminder=? WHERE path=? AND kind=? AND date=?",
                       [id, d.path, d.kind.rawValue, d.date.timeIntervalSince1970])
    }

    public func markNotified(_ d: ImportantDate, _ flags: Int) throws {
        try db.execute("UPDATE important_dates SET notified = notified | ? WHERE path=? AND kind=? AND date=?",
                       [flags, d.path, d.kind.rawValue, d.date.timeIntervalSince1970])
    }
}

public enum ImportantDateNotices {
    /// Which dates get a notice now: 30 days before and 7 days before, once each. A date first seen
    /// at 5 days gets only the 7-day notice. Past dates get none.
    public static func due(_ dates: [ImportantDate], now: Date = Date(), calendar: Calendar = .current) -> [(date: ImportantDate, flags: Int)] {
        dates.compactMap { d in
            let left = d.daysLeft(now: now, calendar: calendar)
            guard left >= 0 else { return nil }
            if left <= 7 && d.notified & 2 == 0 { return (d, 3) }
            if left <= 30 && d.notified & 1 == 0 { return (d, 1) }
            return nil
        }
    }

    /// "passport.pdf expires", for lists and Reminders.
    public static func title(_ d: ImportantDate) -> String {
        let stem = (d.name as NSString).deletingPathExtension
        return switch d.kind {
        case .expiry: "\(stem) expires"
        case .validUntil: "\(stem) valid until"
        case .renewal: "\(stem) renewal"
        case .due: "\(stem) payment due"
        case .warranty: "\(stem) warranty ends"
        }
    }

    /// "Passport.pdf expires in 28 days (11 Mar 2028)".
    public static func line(_ d: ImportantDate, person: String? = nil, now: Date = Date(), calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "d MMM yyyy"
        let what: String = switch d.kind {
        case .expiry: "expires"
        case .validUntil: "is valid until then"
        case .renewal: "renewal is due"
        case .due: "payment is due"
        case .warranty: "warranty ends"
        }
        let who = person.map { "\($0)'s " } ?? ""
        return "\(who)\(d.name): \(what) \(d.relative(now: now, calendar: calendar)) (\(f.string(from: d.date)))"
    }
}
