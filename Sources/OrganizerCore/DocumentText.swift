import AppKit
import Foundation
import PDFKit

/// Pulls readable text out of documents so the AI can understand what they are about.
public enum DocumentText {
    /// Keep prompts small: Apple's on-device model has a limited context window.
    public static let defaultLimit = 2500

    public static func extract(from url: URL, limit: Int = defaultLimit) -> String {
        let text: String
        switch url.pathExtension.lowercased() {
        case "pdf":
            text = pdfText(url, limit: limit)
        case "txt", "md", "csv":
            text = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, encoding: .isoLatin1)) ?? ""
        case "rtf", "rtfd", "doc", "docx", "odt", "html", "htm":
            text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string) ?? ""
        default:
            text = ""
        }
        return clean(text, limit: limit)
    }

    static func pdfText(_ url: URL, limit: Int) -> String {
        guard let doc = PDFDocument(url: url) else { return "" }
        var out = ""
        for i in 0..<min(doc.pageCount, 5) {
            out += (doc.page(at: i)?.string ?? "") + "\n"
            if out.count > limit { break }
        }
        return out
    }

    /// Collapses whitespace and trims to `limit` characters.
    public static func clean(_ s: String, limit: Int) -> String {
        let collapsed = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(collapsed.prefix(limit))
    }
}
