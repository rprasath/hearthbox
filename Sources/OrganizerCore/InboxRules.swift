import Foundation

/// How a rule acts on what it matches.
public enum RuleMode: String, Codable, CaseIterable, Sendable {
    case off
    /// Shows the match in Automations (and on Today) for the user to approve. The default.
    case suggest
    /// Files matches straight away (through the plan's mover, undoable from History). Only when
    /// the user turns it on for that rule.
    case automatic

    public var label: String {
        switch self {
        case .off: "Off"
        case .suggest: "Suggest"
        case .automatic: "Automatic"
        }
    }
}

/// A rule for files that land in an inbox folder (Downloads, Desktop, ~/Hearthbox Inbox).
public struct InboxRule: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A document whose AI topic is clear: file it in its topic folder with the clear name.
        case documentTopic
        /// Screenshots older than `olderThanDays`: to Review.
        case screenshots
        /// Installers and archives older than `olderThanDays`: to Review.
        case installers
        /// The user's own rule.
        case custom
    }

    public enum Destination: String, Codable, CaseIterable, Sendable {
        /// The topic folder in the document library (`topic`, or the AI's topic for documentTopic).
        case topicFolder
        /// The Review folder, where files wait to be restored or trashed.
        case review
    }

    public var id: UUID
    public var kind: Kind
    public var name: String
    public var mode: RuleMode
    /// Custom rules: every condition that is filled in must match.
    public var nameContains: String
    /// Without the dot, e.g. ["pdf", "docx"]. Empty: any.
    public var extensions: [String]
    public var textContains: String
    /// Only files not changed for this many days. Nil: any age.
    public var olderThanDays: Int?
    public var destination: Destination
    /// The topic folder for custom rules.
    public var topic: String
    /// documentTopic: the AI must be at least this sure.
    public var minConfidence: Double

    public init(id: UUID = UUID(), kind: Kind = .custom, name: String, mode: RuleMode = .suggest, nameContains: String = "",
                extensions: [String] = [], textContains: String = "", olderThanDays: Int? = nil,
                destination: Destination = .topicFolder, topic: String = "", minConfidence: Double = 0.8) {
        self.id = id
        self.kind = kind
        self.name = name
        self.mode = mode
        self.nameContains = nameContains
        self.extensions = extensions
        self.textContains = textContains
        self.olderThanDays = olderThanDays
        self.destination = destination
        self.topic = topic
        self.minConfidence = minConfidence
    }

    /// The three rules every library starts with, all in Suggest mode.
    public static let defaults: [InboxRule] = [
        InboxRule(id: UUID(uuidString: "6A0B5C2E-0000-4000-8000-000000000001")!, kind: .documentTopic,
                  name: "File documents with a clear topic", destination: .topicFolder),
        InboxRule(id: UUID(uuidString: "6A0B5C2E-0000-4000-8000-000000000002")!, kind: .screenshots,
                  name: "Old screenshots to Review", olderThanDays: 14, destination: .review),
        InboxRule(id: UUID(uuidString: "6A0B5C2E-0000-4000-8000-000000000003")!, kind: .installers,
                  name: "Old installers to Review", olderThanDays: 30, destination: .review),
    ]

    /// One line describing the rule ("Screenshots not changed for 14 days → Review").
    public var summary: String {
        let dest = destination == .review ? "Review" : (kind == .documentTopic ? "its topic folder" : "\u{201C}\(topic)\u{201D}")
        var parts: [String] = []
        switch kind {
        case .documentTopic: parts.append("Documents the AI is sure about")
        case .screenshots: parts.append("Screenshots")
        case .installers: parts.append("Installers and archives")
        case .custom:
            if !nameContains.isEmpty { parts.append("Name contains \u{201C}\(nameContains)\u{201D}") }
            if !extensions.isEmpty { parts.append(extensions.map { "." + $0 }.joined(separator: ", ")) }
            if !textContains.isEmpty { parts.append("text contains \u{201C}\(textContains)\u{201D}") }
            if parts.isEmpty { parts.append("Any file") }
        }
        if let d = olderThanDays, d > 0 { parts.append("not changed for \(d) day\(d == 1 ? "" : "s")") }
        return parts.joined(separator: ", ") + " \u{2192} " + dest
    }
}

/// A file sitting in an inbox folder, with what the app knows about it.
public struct InboxItem: Sendable, Equatable {
    public var path: String
    public var size: Int64
    public var modified: Date
    public var isFolder: Bool
    /// The AI's reading, when the file is indexed and was read.
    public var analysis: TopicSuggestion?
    /// The document's text, when known (for "text contains").
    public var text: String?

    public init(path: String, size: Int64 = 0, modified: Date, isFolder: Bool = false, analysis: TopicSuggestion? = nil,
                text: String? = nil) {
        self.path = path
        self.size = size
        self.modified = modified
        self.isFolder = isFolder
        self.analysis = analysis
        self.text = text
    }

    public var name: String { (path as NSString).lastPathComponent }
    public var ext: String { (path as NSString).pathExtension.lowercased() }
}

/// A rule matched a file: the move it proposes.
public struct InboxMatch: Identifiable, Equatable, Sendable {
    public var id: String { item.path }
    public var item: InboxItem
    public var ruleID: UUID
    public var ruleName: String
    public var automatic: Bool
    public var move: PlannedMove
}

public enum InboxRules {
    /// Files changed this recently may still be downloading or being saved: never touched.
    public static let settleSeconds: TimeInterval = 60

    /// The guard every rule passes first: the file has settled, is not a partial download or a
    /// hidden file, and is not a folder (except a document package such as .pages).
    public static func isSafeToTouch(_ item: InboxItem, now: Date) -> Bool {
        if item.name.hasPrefix(".") { return false }
        if FolderWatchPlanner.partialExtensions.contains(item.ext) { return false }
        if item.isFolder && !DocumentPackages.extensions.contains(item.ext) && !CleanupScanner.installerExtensions.contains(item.ext) {
            return false
        }
        // A future date counts as just changed.
        if now.timeIntervalSince(item.modified) < settleSeconds { return false }
        return true
    }

    /// Whether `rule` matches `item` (the safety guard is checked separately).
    public static func matches(_ rule: InboxRule, _ item: InboxItem, now: Date) -> Bool {
        if let d = rule.olderThanDays, d > 0, now.timeIntervalSince(item.modified) < Double(d) * 86_400 { return false }
        switch rule.kind {
        case .documentTopic:
            guard FileKind(fileExtension: item.ext) == .document, let a = item.analysis else { return false }
            return a.confidence >= rule.minConfidence && a.topic != Topics.needsYourCall && !a.topic.isEmpty
        case .screenshots:
            return CleanupScanner.isScreenshot(item.name)
        case .installers:
            return CleanupScanner.installerExtensions.contains(item.ext) || item.ext == "app"
        case .custom:
            let conditions = !rule.nameContains.isEmpty || !rule.extensions.isEmpty || !rule.textContains.isEmpty
                || (rule.olderThanDays ?? 0) > 0
            guard conditions else { return false }  // an empty rule never matches everything
            if !rule.nameContains.isEmpty, item.name.range(of: rule.nameContains, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
                return false
            }
            if !rule.extensions.isEmpty {
                let wanted = Set(rule.extensions.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) })
                if !wanted.contains(item.ext) { return false }
            }
            if !rule.textContains.isEmpty {
                guard let text = item.text, text.range(of: rule.textContains, options: [.caseInsensitive, .diacriticInsensitive]) != nil else {
                    return false
                }
            }
            return true
        }
    }

    /// Where a match goes, or nil when the rule cannot place it (no library or Review folder yet).
    static func destination(_ rule: InboxRule, _ item: InboxItem, documentRoot: String?, reviewRoot: String?) -> String? {
        switch rule.destination {
        case .review:
            guard let reviewRoot else { return nil }
            let sub = rule.kind == .custom ? "Automations/\(FileNames.sanitizeFolder(rule.name))" : "Cleanup/\(rule.kind == .screenshots ? CleanupKind.screenshot.label : CleanupKind.oldInstaller.label)"
            return (reviewRoot as NSString).appendingPathComponent("\(sub)/\(item.name)")
        case .topicFolder:
            guard let documentRoot else { return nil }
            let topic = rule.kind == .documentTopic ? (item.analysis?.topic ?? "") : rule.topic
            let clean = FileNames.sanitizeFolder(topic)
            guard !clean.isEmpty else { return nil }
            var name = item.name
            if rule.kind == .documentTopic, FileNames.isMeaningless(item.name), let n = item.analysis?.suggestedName {
                name = FileNames.sanitize(n, keepingExtensionOf: item.name)
            }
            return (documentRoot as NSString).appendingPathComponent("\(clean)/\(name)")
        }
    }

    /// The first rule (in order) that matches each settled file, with its move. Off rules and files
    /// already where the rule would put them are skipped.
    public static func evaluate(_ items: [InboxItem], rules: [InboxRule], now: Date = Date(),
                                documentRoot: String?, reviewRoot: String?, taken: Set<String> = []) -> [InboxMatch] {
        var taken = taken
        var out: [InboxMatch] = []
        for item in items.sorted(by: { $0.path < $1.path }) where isSafeToTouch(item, now: now) {
            for rule in rules where rule.mode != .off && matches(rule, item, now: now) {
                guard let target = destination(rule, item, documentRoot: documentRoot, reviewRoot: reviewRoot),
                      target != item.path else { continue }
                let dest = FileMover.freePath(target, taken: taken)
                taken.insert(dest)
                out.append(InboxMatch(item: item, ruleID: rule.id, ruleName: rule.name, automatic: rule.mode == .automatic,
                                      move: PlannedMove(from: item.path, to: dest)))
                break
            }
        }
        return out
    }

    /// "Automation: Filed 3 documents" / "Automation: Moved 2 files to Review".
    public static func batchLabel(_ matches: [InboxMatch], reviewRoot: String?) -> String {
        let toReview = matches.filter { m in reviewRoot.map { m.move.to.hasPrefix($0 + "/") } ?? false }.count
        let filed = matches.count - toReview
        var parts: [String] = []
        if filed > 0 { parts.append("Filed \(filed) document\(filed == 1 ? "" : "s")") }
        if toReview > 0 { parts.append("\(parts.isEmpty ? "Moved" : "moved") \(toReview) file\(toReview == 1 ? "" : "s") to Review") }
        return "Automation: " + (parts.isEmpty ? "No changes" : parts.joined(separator: ", "))
    }

    /// Lists what sits directly in each inbox folder (not inside subfolders). Packages such as
    /// .pages count as one item.
    public static func list(folders: [String]) -> [InboxItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey]
        var out: [InboxItem] = []
        for folder in folders {
            let urls = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: Array(keys),
                                                                    options: [.skipsHiddenFiles])) ?? []
            for url in urls {
                guard let v = try? url.resourceValues(forKeys: keys), v.isHidden != true else { continue }
                out.append(InboxItem(path: url.standardizedFileURL.path, size: Int64(v.fileSize ?? 0),
                                     modified: v.contentModificationDate ?? Date(), isFolder: v.isDirectory == true))
            }
        }
        return out
    }
}
