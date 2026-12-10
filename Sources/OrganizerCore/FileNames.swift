import Foundation

/// Decides which file names say nothing about the file (camera counters, GUIDs, "Scan 12",
/// "document(3)") and builds clear replacements. Renames are only ever suggested; nothing
/// is renamed until the user approves it.
public enum FileNames {
    /// Longest name stem we suggest, not counting the extension.
    public static let maxStemLength = 80

    /// Words that carry no meaning on their own in a file name.
    static let junkWords: Set<String> = [
        // Cameras and phones
        "img", "image", "images", "dsc", "dscn", "dscf", "dcim", "pxl", "mvimg", "vid", "video", "mov", "dji",
        "gopr", "gp", "gx", "gh", "pict", "cimg", "sam", "photo", "photos", "picture", "pic", "pics", "burst",
        "portrait", "live", "hdr", "pano", "edited", "edit", "export", "exported", "original", "cover",
        // Screens and scanners
        "screenshot", "screenshots", "screen", "shot", "recording", "scan", "scanned", "scanner", "capture",
        "snapshot", "camscanner",
        // Generic names
        "document", "documents", "doc", "docs", "file", "files", "download", "downloads", "untitled", "unnamed",
        "unknown", "new", "copy", "of", "attachment", "attachments", "final", "draft", "page", "pages", "temp",
        "tmp", "output", "print", "printout", "noname",
        // Messaging apps and times of day
        "whatsapp", "wa", "telegram", "signal", "at", "am", "pm",
    ]

    /// True when the name (with or without extension) tells you nothing about the file.
    public static func isMeaningless(_ fileName: String) -> Bool {
        let stem = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        if stem.isEmpty { return true }
        let lower = stem.lowercased()

        // GUIDs, hashes and other long hex strings, with or without separators.
        let compact = lower.filter { $0 != "-" && $0 != "_" && $0 != " " && $0 != "." }
        if compact.count >= 12, compact.allSatisfy(\.isHexDigit), compact.contains(where: \.isNumber) { return true }

        // Words made of letters only; numbers and punctuation are dropped.
        let words = lower.split(whereSeparator: { !$0.isLetter }).map(String.init)
        let meaningful = words.filter { $0.count > 1 && !junkWords.contains($0) && !isHexNoise($0) }
        return meaningful.isEmpty
    }

    /// Fragments like "a3f" between digits in a hash ("9a0c", "e5f") are noise, not words.
    static func isHexNoise(_ word: String) -> Bool {
        word.count <= 3 && word.allSatisfy(\.isHexDigit) && !["bed", "cab", "bad", "dad", "fab", "fee", "add", "ace"].contains(word)
    }

    /// Makes `name` safe as a file name: no "/" or ":", no control characters, single spaces,
    /// no leading dots, and the stem cut to `maxStemLength`. The extension is kept.
    public static func sanitize(_ name: String, keepingExtensionOf original: String? = nil) -> String {
        let originalExt = original.map { ($0 as NSString).pathExtension } ?? ""
        var stem = name
        // Drop the extension if the caller (or the AI) included one; it is added back below.
        if !originalExt.isEmpty, (name as NSString).pathExtension.lowercased() == originalExt.lowercased() {
            stem = (name as NSString).deletingPathExtension
        }
        stem = stem.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        stem = String(stem.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
        stem = stem.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        while stem.hasPrefix(".") || stem.hasPrefix(" ") || stem.hasPrefix("-") { stem.removeFirst() }
        if stem.count > maxStemLength {
            stem = String(stem.prefix(maxStemLength))
            // Cut at a word boundary when one is close.
            if let space = stem.lastIndex(of: " "), stem.distance(from: stem.startIndex, to: space) > maxStemLength - 20 {
                stem = String(stem[..<space])
            }
        }
        stem = stem.trimmingCharacters(in: CharacterSet(charactersIn: " .-_"))
        if stem.isEmpty { return original ?? "Untitled" }
        return originalExt.isEmpty ? stem : "\(stem).\(originalExt)"
    }

    /// A safe folder name ("Bills / Utilities" → "Bills - Utilities"), or "" when nothing is left.
    public static func sanitizeFolder(_ name: String) -> String {
        let s = sanitize(name)
        return s == "Untitled" && !name.localizedCaseInsensitiveContains("untitled") ? "" : s
    }

    /// Keyword fallback for documents: "<yyyy-MM-dd> <Topic> <first meaningful words>".
    public static func documentName(date: Date, topic: String?, text: String, originalName: String,
                                    calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        var parts = [f.string(from: date)]
        if let topic, topic != Topics.needsYourCall { parts.append(topic) }
        let words = firstMeaningfulWords(text, count: 5)
        if !words.isEmpty { parts.append(words) }
        return sanitize(parts.joined(separator: " "), keepingExtensionOf: originalName)
    }

    /// Photos: "2024-12-22 18.14.05.heic" from the capture date. Nil when the current name
    /// already means something or the capture date is unknown.
    public static func photoName(for file: IndexedFile, calendar: Calendar = .current) -> String? {
        guard let captured = file.captured, isMeaningless(file.name) else { return nil }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let ext = file.url.pathExtension.lowercased()
        let stem = f.string(from: captured)
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    static let stopWords: Set<String> = [
        "the", "and", "for", "with", "this", "that", "from", "your", "you", "are", "was", "has", "have", "not",
        "dear", "page", "date", "dated", "name", "please", "sir", "madam", "subject", "ref", "www", "http", "https",
        "com", "into", "our", "all", "any", "per", "will",
    ]

    /// The first few words of the text worth putting in a name, e.g. "HDFC Bank Account Statement".
    static func firstMeaningfulWords(_ text: String, count: Int) -> String {
        var out: [String] = []
        for raw in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "&" }) {
            let w = String(raw)
            guard w.count >= 3, w.contains(where: \.isLetter), !stopWords.contains(w.lowercased()) else { continue }
            if out.contains(where: { $0.lowercased() == w.lowercased() }) { continue }
            // Title case: "STATEMENT" -> "Statement", "period" -> "Period"; short acronyms ("HDFC") stay.
            let word: String
            if w == w.uppercased() { word = w.count > 4 ? w.capitalized : w }
            else { word = w.prefix(1).uppercased() + w.dropFirst() }
            out.append(word)
            if out.count == count { break }
        }
        return out.joined(separator: " ")
    }
}
