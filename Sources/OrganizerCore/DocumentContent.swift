import AppKit
import Foundation
import NaturalLanguage
import PDFKit

// MARK: Full text

/// All the text of a document, for search (the topic AI still reads only the start).
public struct DocumentFullText: Sendable, Equatable {
    public var text: String
    /// Pages read with OCR because they had no text layer (scans).
    public var ocrPages: Int
    public init(text: String, ocrPages: Int = 0) { self.text = text; self.ocrPages = ocrPages }
}

public enum DocumentTextExtractor {
    /// Stored text is capped per file.
    public static let maxCharacters = 200_000
    /// Scanned documents: at most this many pages are read with OCR.
    public static let maxOCRPages = 60

    public static func extract(_ url: URL, ocr: Bool = true) -> DocumentFullText {
        switch url.pathExtension.lowercased() {
        case "pdf":
            guard let doc = PDFDocument(url: url) else { return DocumentFullText(text: "", ocrPages: 0) }
            return pdf(doc, ocr: ocr)
        case "txt", "md", "csv":
            let s = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) ?? ""
            return DocumentFullText(text: cap(s), ocrPages: 0)
        case "rtf", "rtfd", "doc", "docx", "odt", "html", "htm":
            let s = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string) ?? ""
            return DocumentFullText(text: cap(s), ocrPages: 0)
        case "pages", "numbers", "key":
            // iWork files keep a PDF preview (QuickLook/Preview.pdf), in a package or a zip.
            if let data = iWorkPreview(url), let doc = PDFDocument(data: data) { return pdf(doc, ocr: ocr) }
            return DocumentFullText(text: "", ocrPages: 0)
        case "xlsx", "pptx":
            return DocumentFullText(text: cap(officeXMLText(url)), ocrPages: 0)
        default:
            return DocumentFullText(text: "", ocrPages: 0)
        }
    }

    static func pdf(_ doc: PDFDocument, ocr: Bool) -> DocumentFullText {
        var out = ""
        var ocrPages = 0
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            var pageText = page.string ?? ""
            // A page with (almost) no text layer is a scan: read it with OCR.
            if ocr, pageText.trimmingCharacters(in: .whitespacesAndNewlines).count < 20, ocrPages < maxOCRPages,
               let image = render(page) {
                pageText = autoreleasepool { VisionText.accurate(image) }
                ocrPages += 1
            }
            out += pageText + "\n"
            if out.count > maxCharacters { break }
        }
        return DocumentFullText(text: cap(out), ocrPages: ocrPages)
    }

    /// The page as an image about 2,000 px on its long side (≈ 200 dpi for A4), enough for OCR.
    static func render(_ page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = 2000 / max(box.width, box.height)
        let size = NSSize(width: box.width * scale, height: box.height * scale)
        let img = page.thumbnail(of: size, for: .mediaBox)
        var rect = NSRect(origin: .zero, size: img.size)
        return img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    static func iWorkPreview(_ url: URL) -> Data? {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue {
            return try? Data(contentsOf: url.appendingPathComponent("QuickLook/Preview.pdf"))
        }
        return unzip(url, member: "QuickLook/Preview.pdf")
    }

    /// Text of Excel and PowerPoint files: their XML parts without the tags.
    static func officeXMLText(_ url: URL) -> String {
        let members = url.pathExtension.lowercased() == "xlsx" ? ["xl/sharedStrings.xml"] : ["ppt/slides/*.xml"]
        var out = ""
        for m in members {
            guard let data = unzip(url, member: m), let xml = String(data: data, encoding: .utf8) else { continue }
            out += xml.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression) + "\n"
        }
        return out
    }

    /// One member of a zip archive, using the system's unzip (read-only; nothing is written).
    static func unzip(_ url: URL, member: String) -> Data? {
        ProcessGuard.willRun("unzip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", "-qq", url.path, member]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 && !data.isEmpty ? data : nil
    }

    static func cap(_ s: String) -> String {
        let collapsed = s.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return String(collapsed.prefix(maxCharacters))
    }
}

// MARK: Entities

/// Names, organisations, places, dates, amounts, emails, phones and ID-like numbers in a text.
public struct DocumentEntity: Hashable, Sendable, Codable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case person, organization, place, date, amount, email, phone, id
        public var label: String {
            switch self {
            case .person: return "Person"
            case .organization: return "Organization"
            case .place: return "Place"
            case .date: return "Date"
            case .amount: return "Amount"
            case .email: return "Email"
            case .phone: return "Phone"
            case .id: return "ID number"
            }
        }
    }

    public var kind: Kind
    public var value: String
    public init(_ kind: Kind, _ value: String) { self.kind = kind; self.value = value }
}

public enum EntityExtractor {
    /// Names are looked for in the first part of long documents (NLTagger is the slow part).
    static let nameScanLimit = 30_000

    public static func extract(_ text: String) -> [DocumentEntity] {
        var out: [DocumentEntity] = []
        var seen = Set<DocumentEntity>()
        func add(_ e: DocumentEntity) {
            let v = e.value.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters.subtracting(CharacterSet(charactersIn: "₹$€£"))))
            guard v.count >= 2, v.count <= 80 else { return }
            let clean = DocumentEntity(e.kind, v)
            if seen.insert(DocumentEntity(e.kind, v.lowercased())).inserted { out.append(clean) }
        }
        names(String(text.prefix(nameScanLimit))).forEach(add)
        for (kind, pattern) in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(200) {
                let r = m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range
                var v = ns.substring(with: r)
                if kind == .id { v = maskedID(v) }
                if kind == .phone && v.filter(\.isNumber).count < 10 { continue }
                add(DocumentEntity(kind, v))
            }
        }
        return out
    }

    static func names(_ text: String) -> [DocumentEntity] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var out: [DocumentEntity] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            let kind: DocumentEntity.Kind? = switch tag {
            case .personalName?: .person
            case .organizationName?: .organization
            case .placeName?: .place
            default: nil
            }
            if let kind { out.append(DocumentEntity(kind, String(text[range]))) }
            return out.count < 300
        }
        return out
    }

    static let months = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"

    static let patterns: [(DocumentEntity.Kind, String)] = [
        (.email, "[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}"),
        (.date, "\\b(\\d{1,2}[/.-]\\d{1,2}[/.-](?:19|20)\\d{2})\\b"),
        (.date, "\\b((?:19|20)\\d{2}-\\d{2}-\\d{2})\\b"),
        (.date, "\\b(\\d{1,2}(?:st|nd|rd|th)? (?:\(months))[a-z]*,? (?:19|20)\\d{2})\\b"),
        (.date, "\\b((?:\(months))[a-z]* \\d{1,2}(?:st|nd|rd|th)?,? (?:19|20)\\d{2})\\b"),
        (.amount, "((?:₹|rs\\.?|inr|\\$|usd|€|eur|£|gbp)\\s?\\d[\\d,]*(?:\\.\\d{1,2})?)"),
        (.amount, "(\\d[\\d,]*(?:\\.\\d{1,2})?\\s?(?:rupees|inr|usd|dollars|eur|euros))\\b"),
        (.phone, "((?:\\+\\d{1,3}[ -]?)?(?:\\(?\\d{2,5}\\)?[ -]?)?\\d{3,5}[ -]?\\d{4,5})"),
        // National IDs around the world (kept masked): US SSN, UK National Insurance, Canada SIN,
        // India PAN and Aadhaar, passport-like codes, IBAN, card numbers (also masked ones), IFSC,
        // long account or policy numbers.
        (.id, "\\b(\\d{3}-\\d{2}-\\d{4})\\b"),
        (.id, "\\b([A-Z]{2} ?\\d{2} ?\\d{2} ?\\d{2} ?[A-D])\\b"),
        (.id, "\\b(\\d{3}[- ]\\d{3}[- ]\\d{3})\\b"),
        (.id, "\\b([A-Z]{2}\\d{2}(?: ?[A-Z0-9]{4}){3,7}(?: ?[A-Z0-9]{1,3})?)\\b"),
        (.id, "\\b(\\d{4}[ -]\\d{4}[ -]\\d{4}[ -]\\d{4})\\b"),
        (.id, "((?:[x*•]{4}[ -]?){1,3}\\d{4})\\b"),
        (.id, "\\b([A-Z]{1,2}\\d{6,8})\\b"),
        (.id, "\\b([A-Z]{5}\\d{4}[A-Z])\\b"),
        (.id, "\\b(\\d{4} \\d{4} \\d{4})\\b"),
        (.id, "\\b([A-Z]\\d{7})\\b"),
        (.id, "\\b([A-Z]{4}0[A-Z0-9]{6})\\b"),
        (.id, "\\b(\\d{9,18})\\b"),
    ]

    /// ID numbers are kept only as their last 4 characters, like Family profiles ("••••234F").
    static func maskedID(_ s: String) -> String {
        let compact = s.filter { $0.isLetter || $0.isNumber }
        return "••••" + String(compact.suffix(4))
    }

    /// Family members a document mentions: by the deterministic matcher (names, nicknames, date of
    /// birth, last 4 of IDs, email, phone) and by person names that match a profile's first name.
    public static func linkedPeople(fileName: String, text: String, entities: [DocumentEntity],
                                    people: [FamilyProfile]) -> [FamilyProfile] {
        let matcher = PersonMatcher(people: people)
        var ids = Set(matcher.scores(fileName: fileName, text: String(text.prefix(50_000)))
            .filter { $0.score >= 2.5 }.map(\.personID))
        let personNames = entities.filter { $0.kind == .person }.map { $0.value.lowercased() }
        for p in people {
            let first = p.name.split(separator: " ").first.map { $0.lowercased() } ?? ""
            let names = [p.name.lowercased(), first] + p.aliases.map { $0.lowercased() }
            if personNames.contains(where: { n in names.contains { !$0.isEmpty && $0.count >= 3 && (n == $0 || n.split(separator: " ").contains(Substring($0))) } }) {
                ids.insert(p.id)
            }
        }
        return people.filter { ids.contains($0.id) }
    }
}

// MARK: Store and background step

public struct DocumentTextStore: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }
    var db: SQLiteDatabase { index.db }

    public func pending(limit: Int) throws -> [IndexedFile] {
        try db.query("""
            SELECT f.* FROM files f LEFT JOIN doc_text t ON t.path = f.path
            WHERE f.kind='document' AND f.cloud=0 AND \(ProcessOnce.notExtra) AND (t.path IS NULL OR t.modified != f.modified)
            ORDER BY f.modified DESC LIMIT ?
            """, [limit]).map(FileIndex.decode)
    }

    public func pendingCount() throws -> Int {
        Int(try db.query("""
            SELECT COUNT(*) AS n FROM files f LEFT JOIN doc_text t ON t.path = f.path
            WHERE f.kind='document' AND f.cloud=0 AND \(ProcessOnce.notExtra) AND (t.path IS NULL OR t.modified != f.modified)
            """).first?.int("n") ?? 0)
    }

    public func save(_ f: IndexedFile, text: DocumentFullText, entities: [DocumentEntity], at: Date = Date()) throws {
        let json = (try? String(data: JSONEncoder().encode(entities), encoding: .utf8)) ?? "[]"
        try db.execute("""
            INSERT OR REPLACE INTO doc_text (path, modified, text, entities, ocr_pages, analyzed) VALUES (?,?,?,?,?,?)
            """, [f.path, f.modified, text.text, json, text.ocrPages, at])
    }

    public struct Stored: Sendable {
        public var text: String
        public var entities: [DocumentEntity]
        public var ocrPages: Int
    }

    public func stored(paths: [String]) throws -> [String: Stored] {
        var out: [String: Stored] = [:]
        for chunk in stride(from: 0, to: paths.count, by: 200).map({ Array(paths[$0..<min($0 + 200, paths.count)]) }) {
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            for r in try db.query("SELECT path, text, entities, ocr_pages FROM doc_text WHERE path IN (\(marks))", chunk) {
                guard let p = r.string("path") else { continue }
                let ents = (r.string("entities")?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([DocumentEntity].self, from: $0) } ?? []
                out[p] = Stored(text: r.string("text") ?? "", entities: ents, ocrPages: Int(r.int("ocr_pages") ?? 0))
            }
        }
        return out
    }
}

public struct DocumentTextScanner: Sendable {
    public let store: DocumentTextStore
    public var excludedFolders: [String]
    public var extract: @Sendable (URL) -> DocumentFullText

    public init(store: DocumentTextStore, excludedFolders: [String] = [],
                extract: @escaping @Sendable (URL) -> DocumentFullText = { DocumentTextExtractor.extract($0) }) {
        self.store = store
        self.excludedFolders = excludedFolders
        self.extract = extract
    }

    @discardableResult
    public func step(limit: Int, isCancelled: () -> Bool = { false }) throws -> Int {
        let batch = try store.pending(limit: limit)
        for f in batch {
            if isCancelled() { break }
            if store.index.skipIfInCloud(f) { continue }
            if SearchExclusions.isExcluded(f.path, by: excludedFolders) {
                try store.save(f, text: DocumentFullText(text: "", ocrPages: 0), entities: [])
                continue
            }
            let (text, entities) = autoreleasepool { () -> (DocumentFullText, [DocumentEntity]) in
                let t = extract(f.url)
                return (t, EntityExtractor.extract(t.text))
            }
            try store.save(f, text: text, entities: entities)
        }
        return batch.count
    }
}
