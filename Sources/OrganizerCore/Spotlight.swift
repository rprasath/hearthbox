import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// What Hearthbox puts in Spotlight for one file. Built from the same row as in-app search.
public struct SpotlightItem: Equatable, Sendable {
    /// The file's path; Spotlight gives it back when the result is opened.
    public var id: String
    public var domain: String
    public var title: String
    public var snippet: String
    public var keywords: [String]
    public var people: [String]
    public var place: String?
    public var date: Date
    public var contentType: String
    public var thumbnailURL: URL?

    public static let photosDomain = "photos"
    public static let documentsDomain = "documents"

    public static func make(_ d: SearchDocument, file f: IndexedFile, thumbnail: URL?) -> SpotlightItem {
        func split(_ s: String) -> [String] {
            s.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let isDoc = f.kind == .document
        let labels = d.labels.split(separator: " ").map(String.init).filter { !["photo", "video", "document"].contains($0) }
        var keywords: [String] = []
        for k in labels + split(d.people) + split(d.places) + (d.topic.isEmpty ? [] : [d.topic]) where !keywords.contains(k) {
            keywords.append(k)
        }
        let body = d.body.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let snippet = isDoc ? String(body.prefix(300))
            : [split(d.people).joined(separator: ", "), split(d.places).first ?? "", String(body.prefix(120))]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        let type = UTType(filenameExtension: f.url.pathExtension)?.identifier
            ?? (isDoc ? UTType.data.identifier : UTType.image.identifier)
        return SpotlightItem(id: f.path, domain: isDoc ? documentsDomain : photosDomain, title: f.name, snippet: snippet,
                             keywords: Array(keywords.prefix(40)), people: split(d.people), place: split(d.places).first,
                             date: f.bestDate, contentType: type, thumbnailURL: thumbnail)
    }

    /// The Core Spotlight item for this file.
    public func searchableItem() -> CSSearchableItem {
        let a = CSSearchableItemAttributeSet(contentType: UTType(contentType) ?? .item)
        a.title = title
        a.displayName = title
        a.contentDescription = snippet.isEmpty ? nil : snippet
        a.keywords = keywords
        a.namedLocation = place
        a.contentCreationDate = date
        a.thumbnailURL = thumbnailURL
        a.contentURL = URL(fileURLWithPath: id)
        if !people.isEmpty { a.keywords = keywords + people }
        return CSSearchableItem(uniqueIdentifier: id, domainIdentifier: domain, attributeSet: a)
    }
}

/// Spotlight, or a fake in tests.
public protocol SpotlightIndexing: Sendable {
    func index(_ items: [SpotlightItem]) throws
    func remove(ids: [String]) throws
    func removeAll() throws
}

/// The Mac's Spotlight index for this app.
public final class SystemSpotlight: SpotlightIndexing, @unchecked Sendable {
    public static let shared = SystemSpotlight()
    let index = CSSearchableIndex(name: "Hearthbox")

    public func index(_ items: [SpotlightItem]) throws {
        try wait { done in index.indexSearchableItems(items.map { $0.searchableItem() }, completionHandler: done) }
    }

    public func remove(ids: [String]) throws {
        try wait { done in index.deleteSearchableItems(withIdentifiers: ids, completionHandler: done) }
    }

    public func removeAll() throws {
        try wait { done in index.deleteAllSearchableItems(completionHandler: done) }
    }

    private func wait(_ call: (@escaping (Error?) -> Void) -> Void) throws {
        let sem = DispatchSemaphore(value: 0)
        var failure: Error?
        call { failure = $0; sem.signal() }
        if sem.wait(timeout: .now() + 30) == .timedOut { throw CocoaError(.featureUnsupported) }
        if let failure { throw failure }
    }
}

/// Which documents stay out of Spotlight. Spotlight results show a title and a snippet of the text to
/// anyone at the Mac, so tax papers, medical records, IDs and anything with an ID number in it are kept
/// out unless the user includes them (Settings > Privacy). They stay searchable inside Hearthbox.
public enum SpotlightPrivacy {
    /// Words in a topic name that mark it as sensitive ("Tax", "Medical", "ID & Certificates"…).
    public static let sensitiveTopicWords: Set<String> = ["tax", "taxes", "medical", "health", "id", "ids", "identity",
                                                          "passport", "passports", "aadhaar", "certificate", "certificates",
                                                          "ssn", "license", "licence"]

    public static func isSensitiveTopic(_ topic: String) -> Bool {
        topic.lowercased().split(whereSeparator: { !$0.isLetter }).contains { sensitiveTopicWords.contains(String($0)) }
    }

    /// A document is sensitive when its topic is (from the AI or the folder it is sorted into) or its
    /// text has an ID number (Social Security, national ID, passport, account number…).
    public static func isSensitive(topic: String, entities: [DocumentEntity]) -> Bool {
        isSensitiveTopic(topic) || entities.contains { $0.kind == .id }
    }
}

public enum SpotlightSync {
    /// Spotlight turned off: every item comes out.
    public static func removeAll(db: SQLiteDatabase, from spotlight: any SpotlightIndexing) throws {
        try spotlight.removeAll()
        try db.execute("DELETE FROM spotlight_items")
    }

    /// Spotlight turned on: every row is built again, which adds them to Spotlight.
    public static func addEverything(store: SearchStore) throws { try store.markAllDirty() }
}
