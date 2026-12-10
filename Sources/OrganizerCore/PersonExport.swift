import Foundation

/// One file in a person's export: where it is, and where it goes in the export ("Tax/Form 16.pdf").
public struct ExportItem: Hashable, Sendable {
    public let source: String
    public let relativePath: String
    public let topic: String
    public let size: Int64
    public let date: Date
}

/// "Export…" on By Person: a person's documents in topic folders, with an index.html summary,
/// for an encrypted disk image.
public enum PersonExport {
    /// The person's documents that are on this Mac (not in Review, not only in iCloud), in topic folders.
    /// Names that clash in a folder get " (2)".
    public static func plan(paths: [String], index: FileIndex, topic: (IndexedFile) -> String,
                            excludedPrefixes: [String] = []) throws -> [ExportItem] {
        var used = Set<String>()
        var out: [ExportItem] = []
        for p in paths where !excludedPrefixes.contains(where: { p.hasPrefix($0) }) {
            guard let f = try index.file(at: p), f.kind == .document, !f.inCloud,
                  FileManager.default.fileExists(atPath: p) else { continue }
            var t = FileNames.sanitizeFolder(topic(f))
            if t.isEmpty || t == DocumentTopics.notReadYet { t = "Other" }
            let name = f.name
            var rel = "\(t)/\(name)"
            var n = 2
            while used.contains(rel.lowercased()) {
                let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
                rel = "\(t)/\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")
                n += 1
            }
            used.insert(rel.lowercased())
            out.append(ExportItem(source: p, relativePath: rel, topic: t, size: f.size, date: f.bestDate))
        }
        return out.sorted { $0.topic != $1.topic ? $0.topic.localizedStandardCompare($1.topic) == .orderedAscending
                                                 : $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// A one-page summary: documents by topic, each linking to its file inside the image.
    public static func indexHTML(person: String, items: [ExportItem], created: Date = Date()) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        var rows = ""
        var topic = ""
        for i in items {
            if i.topic != topic {
                topic = i.topic
                rows += "<tr class=\"topic\"><th colspan=\"3\">\(escape(topic))</th></tr>\n"
            }
            let href = i.relativePath.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "" }.joined(separator: "/")
            rows += "<tr><td><a href=\"\(href)\">\(escape((i.relativePath as NSString).lastPathComponent))</a></td>"
                + "<td>\(escape(df.string(from: i.date)))</td><td>\(escape(ByteCountFormatter.string(fromByteCount: i.size, countStyle: .file)))</td></tr>\n"
        }
        return """
            <!DOCTYPE html>
            <html><head><meta charset="utf-8"><title>\(escape(person))'s documents</title>
            <style>body{font:15px -apple-system,sans-serif;margin:32px;color:#222}table{border-collapse:collapse;width:100%}
            td,th{padding:6px 8px;text-align:left;border-bottom:1px solid #eee}tr.topic th{padding-top:18px;font-size:17px}
            a{color:#0a58ca;text-decoration:none}p{color:#666}</style></head>
            <body><h1>\(escape(person))'s documents</h1>
            <p>\(items.count) document\(items.count == 1 ? "" : "s") · exported by Hearthbox on \(escape(df.string(from: created)))</p>
            <table>
            \(rows)</table></body></html>
            """
    }

    /// Bytes for the disk image: the files plus room for the file system.
    public static func imageSizeMB(for items: [ExportItem]) -> Int {
        let total = items.reduce(Int64(0)) { $0 + $1.size }
        return Int(Double(total) * 1.15 / 1_048_576) + 32
    }

    /// The image's file name: "Arjun documents 2026-12-10.dmg".
    public static func fileName(person: String, date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return "\(FileNames.sanitizeFolder(person)) documents \(f.string(from: date)).dmg"
    }
}
