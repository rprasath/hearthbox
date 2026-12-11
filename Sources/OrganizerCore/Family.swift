import Foundation

/// One ID or account number of a family member: a label the user picks or types ("Passport",
/// "Social Security number", "Library card") and the last 4 characters only.
public struct PersonID: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var label: String
    public var last4: String
    public init(label: String, number: String, id: UUID = UUID()) {
        self.id = id
        self.label = label.trimmingCharacters(in: .whitespaces)
        self.last4 = FamilyProfile.lastFour(number)
    }
}

/// ID labels around the world: a new person starts with the ones common where this Mac is set up;
/// the menu offers all of them, plus any label the user types.
public enum IDLabels {
    public static let byRegion: [String: [String]] = [
        "US": ["Social Security number", "Driver's license", "Passport", "Health insurance", "Bank account"],
        "IN": ["PAN", "Aadhaar", "Passport", "Insurance policy", "Bank account"],
        "GB": ["National Insurance number", "Passport", "Driving licence", "NHS number", "Bank account"],
        "CA": ["Social Insurance number", "Driver's licence", "Passport", "Health card", "Bank account"],
        "AU": ["Tax file number", "Driver licence", "Passport", "Medicare", "Bank account"],
    ]
    public static let other = ["National ID", "Tax ID", "Passport", "Driver's license", "Insurance policy", "Bank account"]

    /// Default rows for a new person, by region code ("US", "IN"…); anything else gets `other`.
    public static func defaults(region: String?) -> [String] { region.flatMap { byRegion[$0.uppercased()] } ?? other }

    /// Every label of every region, once, in a stable order (the Mac's own region first).
    public static func all(region: String? = nil) -> [String] {
        var out: [String] = []
        let regions = ["US", "IN", "GB", "CA", "AU"]
        for l in defaults(region: region) + regions.flatMap({ byRegion[$0]! }) + other where !out.contains(l) { out.append(l) }
        return out
    }

    /// The old fixed kinds (before 1.0.1), by their stored key.
    public static let legacy: [String: String] = ["pan": "PAN", "aadhaar": "Aadhaar", "passport": "Passport",
                                                  "insurancePolicy": "Insurance policy", "bankAccount": "Bank account"]

    /// Words that mark an ID number nearby in a document: every label, plus common abbreviations.
    public static let keywords: [String] = {
        var words = Set(all().map { $0.lowercased() })
        words.formUnion(["ssn", "social security", "sin", "tfn", "ni number", "nino", "nhs", "medicare", "dl", "licence", "license",
                         "passport", "file no", "aadhaar", "aadhar", "uid", "uidai", "vid", "enrolment", "pan", "permanent account",
                         "policy", "certificate no", "member id", "insurance", "account", "a/c", "acct", "ac no", "card",
                         "customer id", "iban", "id no", "id number", "national id", "tax id", "health card"])
        return words.sorted()
    }()
}

/// A family member. Lives only in the local index database.
public struct FamilyProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: Int64
    public var name: String
    public var aliases: [String]
    public var relationship: String
    public var dateOfBirth: Date?
    public var employerOrSchool: String
    /// Labelled ID and account numbers: last 4 characters only, never the full number.
    public var ids: [PersonID]
    public var emails: [String]
    public var phones: [String]

    public init(id: Int64 = 0, name: String, aliases: [String] = [], relationship: String = "", dateOfBirth: Date? = nil,
                employerOrSchool: String = "", ids: [PersonID] = [],
                emails: [String] = [], phones: [String] = []) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.relationship = relationship
        self.dateOfBirth = dateOfBirth
        self.employerOrSchool = employerOrSchool
        self.ids = ids.map { var i = $0; i.last4 = Self.lastFour(i.last4); return i }
        self.emails = emails
        self.phones = phones
    }

    enum CodingKeys: String, CodingKey {
        case id, name, aliases, relationship, dateOfBirth, employerOrSchool, ids, identifiers, emails, phones
    }

    /// Reads both forms: labelled `ids`, and the fixed `identifiers` of versions before 1.0.1.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        name = try c.decode(String.self, forKey: .name)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        relationship = try c.decodeIfPresent(String.self, forKey: .relationship) ?? ""
        dateOfBirth = try c.decodeIfPresent(Date.self, forKey: .dateOfBirth)
        employerOrSchool = try c.decodeIfPresent(String.self, forKey: .employerOrSchool) ?? ""
        emails = try c.decodeIfPresent([String].self, forKey: .emails) ?? []
        phones = try c.decodeIfPresent([String].self, forKey: .phones) ?? []
        if let ids = try c.decodeIfPresent([PersonID].self, forKey: .ids) {
            self.ids = ids
        } else {
            let old = (try? c.decodeIfPresent([String: String].self, forKey: .identifiers)) ?? [:]
            let order = ["pan", "aadhaar", "passport", "insurancePolicy", "bankAccount"]
            self.ids = old.sorted { (order.firstIndex(of: $0.key) ?? 99) < (order.firstIndex(of: $1.key) ?? 99) }
                .map { PersonID(label: IDLabels.legacy[$0.key] ?? $0.key, number: $0.value) }
        }
    }

    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(aliases, forKey: .aliases)
        try c.encode(relationship, forKey: .relationship)
        try c.encodeIfPresent(dateOfBirth, forKey: .dateOfBirth)
        try c.encode(employerOrSchool, forKey: .employerOrSchool)
        try c.encode(ids, forKey: .ids)
        try c.encode(emails, forKey: .emails)
        try c.encode(phones, forKey: .phones)
    }

    /// Keeps only the last 4 letters/digits of an ID or account number.
    public static func lastFour(_ s: String) -> String {
        String(s.filter { $0.isLetter || $0.isNumber }.suffix(4)).uppercased()
    }

    /// What the AI is told about this person: no ID digits, no contact details.
    public var aiSummary: String {
        var parts = [name]
        if !aliases.isEmpty { parts.append("also called " + aliases.joined(separator: ", ")) }
        if !relationship.isEmpty { parts.append(relationship) }
        if let d = dateOfBirth {
            parts.append("born \(Calendar(identifier: .gregorian).component(.year, from: d))")
        }
        if !employerOrSchool.isEmpty { parts.append("works/studies at " + employerOrSchool) }
        return parts.joined(separator: "; ")
    }
}

public struct PersonMatch: Hashable, Sendable {
    public var personID: Int64
    public var score: Double
    public var reasons: [String]
}

public enum PersonDecision: Hashable, Sendable {
    /// One person clearly matches.
    case person(Int64, reasons: [String])
    /// Several people (or a weak hint): the AI may decide.
    case ambiguous([Int64])
    case none
}

/// Finds which family member a document is about, without AI: names and nicknames (whole words),
/// date of birth, the last 4 characters of IDs next to an ID keyword, email and phone.
public struct PersonMatcher: Sendable {
    public var people: [FamilyProfile]
    public init(people: [FamilyProfile]) { self.people = people }

    /// A clear winner needs this score and this lead over the next person.
    static let decisiveScore = 3.0
    static let decisiveLead = 2.0

    public func scores(fileName: String, text: String) -> [PersonMatch] {
        let haystack = fileName + "\n" + text
        let lower = haystack.lowercased()
        let digits = haystack.filter(\.isNumber)
        var out: [PersonMatch] = []
        for p in people {
            var score = 0.0
            var reasons: [String] = []

            let full = p.name.trimmingCharacters(in: .whitespaces)
            let parts = full.split(separator: " ").map(String.init)
            if parts.count > 1, Self.containsWord(full, in: lower) {
                score += 3; reasons.append("full name")
            } else if let first = parts.first, first.count >= 3, Self.containsWord(first, in: lower) {
                score += parts.count > 1 ? 1.5 : 2.5; reasons.append("name")
            }
            if p.aliases.contains(where: { $0.count >= 3 && Self.containsWord($0, in: lower) }) {
                score += 2; reasons.append("nickname")
            }
            if let dob = p.dateOfBirth, Self.dateForms(dob).contains(where: { lower.contains($0) }) {
                score += 3; reasons.append("date of birth")
            }
            // By the last 4, whatever the label: next to an ID word (SSN, passport, account…) it is
            // strong; an ID-like number (masked or 6+ characters) ending in them alone is a hint.
            for pid in p.ids where pid.last4.count == 4 {
                if Self.idEndingIn(pid.last4, near: IDLabels.keywords, in: lower) {
                    score += 4; reasons.append(pid.label)
                } else if Self.idEndingIn(pid.last4, near: nil, in: lower) {
                    score += 2; reasons.append(pid.label + " (last 4)")
                }
            }
            if p.emails.contains(where: { !$0.isEmpty && lower.contains($0.lowercased()) }) {
                score += 4; reasons.append("email")
            }
            for phone in p.phones {
                let d = String(phone.filter(\.isNumber).suffix(10))
                if d.count >= 8, digits.contains(d) { score += 4; reasons.append("phone"); break }
            }
            if score > 0 { out.append(PersonMatch(personID: p.id, score: score, reasons: reasons)) }
        }
        return out.sorted { $0.score > $1.score }
    }

    public func decide(fileName: String, text: String) -> PersonDecision {
        let s = scores(fileName: fileName, text: text)
        guard let best = s.first else { return .none }
        let second = s.dropFirst().first?.score ?? 0
        if best.score >= Self.decisiveScore && best.score - second >= Self.decisiveLead {
            return .person(best.personID, reasons: best.reasons)
        }
        return .ambiguous(s.map(\.personID))
    }

    /// Case-insensitive whole-word match ("Ravi" does not match "Ravindra" or "Bravi").
    static func containsWord(_ word: String, in lowerText: String) -> Bool {
        let w = word.lowercased().trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return false }
        var searchFrom = lowerText.startIndex
        while let r = lowerText.range(of: w, range: searchFrom..<lowerText.endIndex) {
            let before = r.lowerBound == lowerText.startIndex ? nil : lowerText[lowerText.index(before: r.lowerBound)]
            let after = r.upperBound == lowerText.endIndex ? nil : lowerText[r.upperBound]
            let isBoundary: (Character?) -> Bool = { c in c.map { !($0.isLetter || $0.isNumber) } ?? true }
            if isBoundary(before) && isBoundary(after) { return true }
            searchFrom = lowerText.index(after: r.lowerBound)
        }
        return false
    }

    /// The date written the common ways: 05/03/1985, 05-03-1985, 05.03.1985, 1985-03-05,
    /// 03/05/1985, 5 March 1985, 5 Mar 1985, March 5, 1985 (all lowercased).
    static func dateForms(_ d: Date) -> [String] {
        // The date picker gives local midnight, so read it back in the local time zone.
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day], from: d)
        guard let y = c.year, let m = c.month, let day = c.day else { return [] }
        let dd = String(format: "%02d", day), mm = String(format: "%02d", m)
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                      "october", "november", "december"]
        let month = months[m - 1], mon = String(month.prefix(3))
        return ["\(dd)/\(mm)/\(y)", "\(dd)-\(mm)-\(y)", "\(dd).\(mm).\(y)", "\(y)-\(mm)-\(dd)", "\(mm)/\(dd)/\(y)",
                "\(day) \(month) \(y)", "\(dd) \(month) \(y)", "\(day) \(mon) \(y)", "\(dd) \(mon) \(y)",
                "\(dd)-\(mon)-\(y)", "\(month) \(day), \(y)", "\(mon) \(day), \(y)"]
    }

    /// True when a number/code ending in `last4` (e.g. "XXXX1234", "****1234", "ABCDE1234F") appears
    /// within 60 characters after an ID keyword.
    static func idEndingIn(_ last4: String, near keywords: [String]?, in lowerText: String) -> Bool {
        let target = last4.lowercased()
        let chars = Array(lowerText)
        var tokens: [(start: Int, text: String)] = []
        var i = 0
        while i < chars.count {
            if chars[i].isLetter || chars[i].isNumber || chars[i] == "*" {
                let start = i
                var t = ""
                // Allow spaces/dashes inside long numbers like "1234 5678 9012".
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "*"
                        || ((chars[i] == " " || chars[i] == "-") && i + 1 < chars.count && chars[i + 1].isNumber && t.last?.isNumber == true) {
                    if chars[i] != " " && chars[i] != "-" { t.append(chars[i]) }
                    i += 1
                }
                tokens.append((start, t))
            } else { i += 1 }
        }
        for tok in tokens where tok.text.count >= 4 && tok.text.hasSuffix(target) && tok.text.contains(where: \.isNumber) {
            guard let keywords else {
                // No ID word: only an ID-looking token (masked, or 6+ characters) counts.
                if tok.text.count >= 6 && (tok.text.contains("*") || tok.text.contains("x") || tok.text.count >= 8) { return true }
                continue
            }
            let from = max(0, tok.start - 60)
            let window = String(chars[from..<tok.start])
            if keywords.contains(where: { window.contains($0) }) { return true }
        }
        return false
    }
}

/// How approved documents are arranged in the library.
public enum DocumentLayout: String, Codable, CaseIterable, Sendable {
    /// Documents/Tax/file.pdf
    case topic
    /// Documents/Emily/Tax/file.pdf
    case personTopic
    /// Documents/Tax/Emily/file.pdf
    case topicPerson

    public var label: String {
        switch self {
        case .topic: return "Topic"
        case .personTopic: return "Person, then topic"
        case .topicPerson: return "Topic, then person"
        }
    }

    /// Folder (relative to the documents library) for a topic and person. Files about no one in
    /// particular go to "Shared" in the person layouts.
    public func folder(topic: String, person: String?) -> String {
        let who = FileNames.sanitize(person ?? People.shared)
        switch self {
        case .topic: return topic
        case .personTopic: return "\(who)/\(topic)"
        case .topicPerson: return "\(topic)/\(who)"
        }
    }
}

public enum People {
    /// Folder and label for documents that belong to the whole family or to nobody in particular.
    public static let shared = "Shared"
    /// What the AI answers when no profile fits.
    public static let sharedOrUnknown = "Shared/Unknown"
}
