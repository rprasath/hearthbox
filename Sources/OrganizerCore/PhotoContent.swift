import CoreGraphics
import Foundation

/// What is in a photo, for search: things and scenes (Vision's labels) and any words in it.
public struct PhotoContent: Sendable, Equatable {
    /// Vision labels with their confidence, best first ("dog", "beach", "birthday_cake").
    public var labels: [(name: String, confidence: Double)]
    /// Words recognised in the photo (signs, screenshots, receipts).
    public var text: String

    public init(labels: [(name: String, confidence: Double)] = [], text: String = "") {
        self.labels = labels
        self.text = text
    }

    public static func == (a: PhotoContent, b: PhotoContent) -> Bool {
        a.text == b.text && a.labels.map(\.name) == b.labels.map(\.name)
    }
}

public protocol PhotoContentAnalyzing: Sendable {
    func analyze(_ image: CGImage) throws -> PhotoContent
}

/// Words added to a photo's labels so everyday words find it: plain names for Vision's
/// identifiers ("birthday_cake" → "birthday cake"), parents ("puppy" and "beagle" → "dog") and
/// common synonyms ("shore" → "beach", "sea").
public enum LabelSynonyms {
    /// Label → extra words. Keys are Vision identifiers; values are searchable words.
    static let extra: [String: [String]] = {
        var m: [String: [String]] = [
            // Animals
            "canine": ["dog"], "dog": ["puppy", "pet"], "puppy": ["dog", "pet"], "feline": ["cat"],
            "cat": ["kitten", "pet"], "adult_cat": ["cat", "pet"], "kitten": ["cat", "pet"],
            "bird": ["birds"], "poultry": ["chicken", "bird"], "horse": ["pony"], "fish": ["fishes"],
            "cetacean": ["whale", "dolphin"], "equestrian": ["horse", "riding"], "rodent": ["mouse", "rat"],
            // Places and scenes
            "beach": ["sea", "seaside", "shore"], "shore": ["beach", "sea", "coast"], "ocean": ["sea", "beach"],
            "sand": ["beach"], "sand_dune": ["desert", "sand"], "seashell": ["beach", "shell"],
            "mountain": ["mountains", "hills", "hill"], "hill": ["hills", "mountain"], "forest": ["woods", "trees", "jungle"],
            "jungle": ["forest"], "lake": ["water"], "river": ["water", "stream"], "creek": ["river", "stream"],
            "waterfall": ["falls", "water"], "snow": ["winter", "snowy"], "sky": ["skies"], "blue_sky": ["sky"],
            "night_sky": ["night", "stars", "sky"], "sunset_sunrise": ["sunset", "sunrise", "dusk", "dawn"],
            "cityscape": ["city", "skyline"], "skyscraper": ["city", "building"], "domicile": ["house", "home"],
            "house_single": ["house", "home"], "interior_room": ["indoors", "room"], "outdoor": ["outdoors", "outside"],
            "park": ["garden"], "garden": ["park", "plants"], "playground": ["park", "swing", "slide"],
            "temple": ["mandir", "shrine"], "religious_building": ["temple", "church", "mosque"],
            "amusement_park": ["theme park", "rides"], "pool": ["swimming pool", "swimming"],
            // People and events
            "people": ["person", "group"], "crowd": ["people", "group"], "child": ["kid", "kids", "children"],
            "baby": ["infant", "newborn", "kid"], "adult": ["person"], "bride": ["wedding"], "groom": ["wedding"],
            "wedding": ["marriage"], "birthday_cake": ["birthday", "cake", "party"], "celebration": ["party", "festival"],
            "graduation": ["convocation", "ceremony"], "rangoli": ["diwali", "festival", "kolam"],
            "fireworks": ["diwali", "celebration", "crackers"], "firecracker": ["diwali", "crackers"],
            "christmas_tree": ["christmas", "xmas"], "christmas_decoration": ["christmas", "xmas"],
            "sari": ["saree"], "concert": ["music", "show"], "performance": ["show", "stage"],
            "selfie": ["self portrait"],
            // Food
            "food": ["meal"], "cake": ["dessert"], "cake_regular": ["cake"], "cupcake": ["cake"],
            "biryani": ["rice", "food"], "curry": ["food"], "dosa": ["food", "south indian"],
            "naan": ["bread", "roti"], "samosa": ["snack"], "ice_cream": ["icecream", "dessert"],
            // Things
            "automobile": ["car"], "car": ["automobile", "vehicle"], "bicycle": ["cycle", "bike"],
            "motorcycle": ["bike", "motorbike"], "airplane": ["plane", "flight", "aeroplane"], "aircraft": ["plane"],
            "train": ["railway"], "railroad": ["train", "railway"], "boat": ["ship"], "phone": ["mobile"],
            "computer": ["laptop", "pc"], "book": ["books"], "flower": ["flowers"], "tree": ["trees"],
            // Paper
            "document": ["paper", "scan"], "printed_page": ["document", "paper", "page"], "receipt": ["bill", "invoice"],
            "screenshot": ["screen", "screen shot"], "handwriting": ["note", "notes", "handwritten"],
            "passport": ["id", "travel document"], "credit_card": ["card"], "currency": ["money", "cash", "notes"],
            "map": ["maps"], "whiteboard": ["board"], "chalkboard": ["blackboard", "board"],
        ]
        // Every dog breed is a dog.
        for breed in ["australian_shepherd", "basenji", "basset", "beagle", "bernese_mountain", "bichon", "bulldog",
                      "chihuahua", "collie", "corgi", "dachshund", "dalmatian", "doberman", "german_shepherd",
                      "greyhound", "hound", "husky", "irish_wolfhound", "jack_russell_terrier", "malamute", "malinois",
                      "mastiff", "newfoundland", "pitbull", "pomeranian", "poodle", "pug", "retriever", "ridgeback",
                      "rottweiler", "saint_bernard", "schnauzer", "setter", "sheepdog", "shih_tzu", "terrier"] {
            m[breed, default: []] += ["dog", "puppy", "pet"]
        }
        return m
    }()

    /// The words to index for some labels: each label as words plus its extras, no repeats.
    public static func expand(_ labels: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        func add(_ w: String) { if seen.insert(w).inserted { out.append(w) } }
        for l in labels {
            add(l.replacingOccurrences(of: "_", with: " "))
            // "golden_retriever" has no entry of its own: its last word ("retriever") does.
            let parent = l.split(separator: "_").last.map(String.init) ?? l
            for e in extra[l] ?? extra[parent] ?? [] { add(e) }
        }
        return out
    }
}

/// Labels and words found in photos, kept per file in the index.
public struct PhotoContentStore: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }
    var db: SQLiteDatabase { index.db }

    /// Labels below this confidence are not kept.
    public static let minimumConfidence = 0.35

    /// Photos not looked at yet (or changed since), newest first. Photos under `excluded` folders are
    /// left out: they are saved empty by `skip`.
    public func pending(limit: Int) throws -> [IndexedFile] {
        try db.query("""
            SELECT f.* FROM files f LEFT JOIN photo_content c ON c.path = f.path
            WHERE f.kind='photo' AND f.cloud=0 AND \(ProcessOnce.notExtra) AND (c.path IS NULL OR c.modified != f.modified)
            ORDER BY COALESCE(f.captured, f.modified) DESC LIMIT ?
            """, [limit]).map(FileIndex.decode)
    }

    public func pendingCount() throws -> Int {
        Int(try db.query("""
            SELECT COUNT(*) AS n FROM files f LEFT JOIN photo_content c ON c.path = f.path
            WHERE f.kind='photo' AND f.cloud=0 AND \(ProcessOnce.notExtra) AND (c.path IS NULL OR c.modified != f.modified)
            """).first?.int("n") ?? 0)
    }

    public func save(_ f: IndexedFile, _ content: PhotoContent, at: Date = Date()) throws {
        let kept = content.labels.filter { $0.confidence >= Self.minimumConfidence }.map(\.name)
        try db.execute("""
            INSERT OR REPLACE INTO photo_content (path, modified, labels, text, analyzed) VALUES (?,?,?,?,?)
            """, [f.path, f.modified, kept.joined(separator: " "), String(content.text.prefix(20_000)), at])
    }

    /// Path → (labels, words in the photo).
    public func content(paths: [String]) throws -> [String: (labels: [String], text: String)] {
        var out: [String: (labels: [String], text: String)] = [:]
        for chunk in stride(from: 0, to: paths.count, by: 500).map({ Array(paths[$0..<min($0 + 500, paths.count)]) }) {
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            for r in try db.query("SELECT path, labels, text FROM photo_content WHERE path IN (\(marks))", chunk) {
                guard let p = r.string("path") else { continue }
                out[p] = ((r.string("labels") ?? "").split(separator: " ").map(String.init), r.string("text") ?? "")
            }
        }
        return out
    }
}

/// Looks at photos in the background: decodes a 2048 px version and asks the analyzer.
public struct PhotoContentScanner: Sendable {
    public let store: PhotoContentStore
    public let analyzer: any PhotoContentAnalyzing
    /// Folders whose files are not read for text or content (Search settings).
    public var excludedFolders: [String]

    public init(store: PhotoContentStore, analyzer: any PhotoContentAnalyzing, excludedFolders: [String] = []) {
        self.store = store
        self.analyzer = analyzer
        self.excludedFolders = excludedFolders
    }

    /// Returns how many photos were done (0 when nothing is left).
    @discardableResult
    public func step(limit: Int, isCancelled: () -> Bool = { false }) throws -> Int {
        let batch = try store.pending(limit: limit)
        for f in batch {
            if isCancelled() { break }
            if store.index.skipIfInCloud(f) { continue }
            if SearchExclusions.isExcluded(f.path, by: excludedFolders) {
                try store.save(f, PhotoContent())
                continue
            }
            let content = autoreleasepool { () -> PhotoContent in
                guard let image = PhotoMetadata.thumbnail(of: f.url, maxPixel: 2048) else { return PhotoContent() }
                return (try? analyzer.analyze(image)) ?? PhotoContent()
            }
            try store.save(f, content)
        }
        return batch.count
    }
}

/// Folders the user keeps out of text indexing.
public enum SearchExclusions {
    public static func isExcluded(_ path: String, by folders: [String]) -> Bool {
        folders.contains { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }
}
