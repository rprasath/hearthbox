import Foundation

/// Every place the sidebar can take you. Raw values are saved to remember the selection.
public enum SidebarItem: String, CaseIterable, Hashable, Sendable {
    case today, search
    // Photos
    case library, people, memories, places, similar, photoDuplicates
    // Documents
    case allDocuments, ask, toSort, byPerson, documentDuplicates
    // Mac cleanup
    case freeUp, cleanup, space
    // Safety & setup
    case protection, oneLibrary, iCloudSpace, backup, automations, review, history

    /// The saved selection of any version, as one of today's items. Older versions saved
    /// photos, documents, sortDocuments, duplicates and family; unknown values open the library.
    public static func restore(_ saved: String?) -> SidebarItem {
        guard let saved else { return .today }
        if let item = SidebarItem(rawValue: saved) { return item }
        switch saved {
        case "photos": return .library
        case "documents": return .allDocuments
        case "sortDocuments": return .toSort
        case "duplicates": return .photoDuplicates
        case "family": return .byPerson
        default: return .library
        }
    }
}

/// The collapsible groups of the sidebar.
public enum SidebarSection: String, CaseIterable, Sendable {
    case photos, documents, macCleanup, safety, folders

    public var title: String {
        switch self {
        case .photos: "Photos"
        case .documents: "Documents"
        case .macCleanup: "Mac Cleanup"
        case .safety: "Safety & Setup"
        case .folders: "Your folders"
        }
    }

    /// Collapsed sections, saved as one string ("photos,safety").
    public static func decode(_ s: String) -> Set<SidebarSection> {
        Set(s.split(separator: ",").compactMap { SidebarSection(rawValue: String($0)) })
    }

    public static func encode(_ set: Set<SidebarSection>) -> String {
        set.map(\.rawValue).sorted().joined(separator: ",")
    }
}

/// Which duplicates a duplicates screen shows.
public enum DuplicateScope: String, Sendable {
    /// Photos and videos.
    case media
    /// Documents and every other kind of file, so no duplicate is left without a screen.
    case documents

    public func includes(_ kind: FileKind) -> Bool {
        switch self {
        case .media: kind == .photo || kind == .video
        case .documents: kind != .photo && kind != .video
        }
    }

    public func filter(_ groups: [DuplicateGroup]) -> [DuplicateGroup] { groups.filter { includes($0.fileKind) } }
}

/// Documents grouped by the topic folder they are in or are going to.
public enum DocumentTopics {
    public static let notReadYet = "Not read yet"

    /// Files already sorted into the document library keep their folder's topic; others take
    /// the AI's suggestion (or your change to it); unread files wait in "Not read yet".
    public static func topic(of f: IndexedFile, libraryRoot: String?, chosen: String?, analysis: DocumentAnalysis?) -> String {
        if let root = libraryRoot {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if f.path.hasPrefix(prefix) {
                let rest = f.path.dropFirst(prefix.count).split(separator: "/")
                if rest.count > 1 { return String(rest[0]) }
            }
        }
        return chosen ?? analysis?.suggestion.topic ?? notReadYet
    }

    /// Topic → files (newest first), topics in name order with "Not read yet" last.
    public static func group(_ files: [IndexedFile], topic: (IndexedFile) -> String) -> [(topic: String, files: [IndexedFile])] {
        let groups = Dictionary(grouping: files, by: topic)
        return groups.keys.sorted { a, b in
            if (a == notReadYet) != (b == notReadYet) { return b == notReadYet }
            return a.localizedStandardCompare(b) == .orderedAscending
        }.map { ($0, groups[$0]!.sorted { $0.bestDate > $1.bestDate }) }
    }
}

/// A family member's documents.
public enum PersonDocuments {
    /// Documents the AI or you assigned to the person first (newest first), then documents that
    /// mention their name or a nickname (search index, best match first). Each file appears once.
    public static func paths(for person: FamilyProfile, index: FileIndex, limit: Int = 500) throws -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        let assigned = try index.db.query("""
            SELECT a.path FROM doc_analysis a JOIN files f ON f.path = a.path
            WHERE a.person_id = ? AND f.kind = 'document' ORDER BY f.modified DESC
            """, [person.id])
        for r in assigned { if let p = r.string("path"), seen.insert(p).inserted { out.append(p) } }
        let names = [person.name] + person.aliases.filter { $0.count >= 3 }
        for name in names where !name.trimmingCharacters(in: .whitespaces).isEmpty {
            // The whole name as a phrase, anywhere: linked people, the text, the file name.
            let hits = try SearchStore(index: index).search(SearchFilters(words: ["\"\(name)\""], kinds: [.document]), limit: limit)
            for h in hits where seen.insert(h.path).inserted { out.append(h.path) }
        }
        return Array(out.prefix(limit))
    }
}

/// The four places of the sidebar (plan v2, 1.5.0). Each holds screens, shown as chips at the top.
public enum Place: String, CaseIterable, Hashable, Sendable {
    case home, photos, documents, cleanUp

    public var title: String {
        switch self {
        case .home: "Home"
        case .photos: "Photos"
        case .documents: "Documents"
        case .cleanUp: "Clean up"
        }
    }

    public var icon: String {
        switch self {
        case .home: "house"
        case .photos: "photo.on.rectangle"
        case .documents: "doc.text"
        case .cleanUp: "sparkles"
        }
    }

    /// The screens of this place, in chip order; the first opens when the place is chosen.
    public func chips(showPeople: Bool = true) -> [SidebarItem] {
        switch self {
        case .home: [.today, .backup, .oneLibrary, .protection, .iCloudSpace, .review, .history]
        case .photos: [.library] + (showPeople ? [.people] : []) + [.places, .memories, .similar, .photoDuplicates]
        case .documents: [.allDocuments, .toSort, .byPerson, .documentDuplicates, .ask]
        case .cleanUp: [.freeUp, .cleanup, .space, .automations]
        }
    }
}

extension SidebarItem {
    public var place: Place {
        switch self {
        case .today, .search, .protection, .oneLibrary, .iCloudSpace, .backup, .review, .history: .home
        case .library, .people, .memories, .places, .similar, .photoDuplicates: .photos
        case .allDocuments, .ask, .toSort, .byPerson, .documentDuplicates: .documents
        case .freeUp, .cleanup, .space, .automations: .cleanUp
        }
    }

    /// The chip's name.
    public var chipTitle: String {
        switch self {
        case .today: "Overview"
        case .search: "Search"
        case .library: "All"
        case .people: "People"
        case .memories: "Memories"
        case .places: "Places"
        case .similar: "Similar"
        case .photoDuplicates, .documentDuplicates: "Duplicates"
        case .allDocuments: "All"
        case .ask: "Ask"
        case .toSort: "To sort"
        case .byPerson: "By person"
        case .freeUp: "Free up space"
        case .cleanup: "Downloads and Desktop"
        case .space: "Disk space"
        case .protection: "Protection"
        case .oneLibrary: "One library"
        case .iCloudSpace: "iCloud space"
        case .backup: "Backup"
        case .automations: "Keep it tidy"
        case .review: "Review"
        case .history: "History"
        }
    }
}
