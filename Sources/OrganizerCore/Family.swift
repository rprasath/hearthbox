import Foundation

/// Kinds of ID the user can record for a family member. Only the last 4 characters are kept.
public enum IdentifierKind: String, Codable, CaseIterable, Sendable {
    case pan, aadhaar, passport, insurancePolicy, bankAccount

    public var label: String {
        switch self {
        case .pan: return "PAN"
        case .aadhaar: return "Aadhaar"
        case .passport: return "Passport"
        case .insurancePolicy: return "Insurance policy"
        case .bankAccount: return "Bank account"
        }
    }

    /// Words that appear near this kind of number in documents.
    var keywords: [String] {
        switch self {
        case .pan: return ["pan", "permanent account"]
        case .aadhaar: return ["aadhaar", "aadhar", "uid", "uidai", "enrolment", "vid"]
        case .passport: return ["passport", "file no"]
        case .insurancePolicy: return ["policy", "certificate no", "member id", "insurance"]
        case .bankAccount: return ["account", "a/c", "acct", "ac no", "card", "customer id"]
        }
    }
}

/// A family member. Lives only in the local index database.
public struct FamilyProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: Int64
    public var name: String
    public var aliases: [String]
    public var relationship: String
    public var dateOfBirth: Date?
    public var employerOrSchool: String
    /// Last 4 characters only, never the full number.
    public var identifiers: [IdentifierKind: String]
    public var emails: [String]
    public var phones: [String]

    public init(id: Int64 = 0, name: String, aliases: [String] = [], relationship: String = "", dateOfBirth: Date? = nil,
                employerOrSchool: String = "", identifiers: [IdentifierKind: String] = [:],
                emails: [String] = [], phones: [String] = []) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.relationship = relationship
        self.dateOfBirth = dateOfBirth
        self.employerOrSchool = employerOrSchool
        self.identifiers = identifiers.mapValues(Self.lastFour)
        self.emails = emails
        self.phones = phones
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
            for (kind, last4) in p.identifiers where last4.count == 4 {
                if Self.idEndingIn(last4, near: kind.keywords, in: lower) { score += 4; reasons.append(kind.label) }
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
    static func idEndingIn(_ last4: String, near keywords: [String], in lowerText: String) -> Bool {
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
    /// Documents/Amma/Tax/file.pdf
    case personTopic
    /// Documents/Tax/Amma/file.pdf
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
