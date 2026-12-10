import Foundation

/// Paper scanned with an iPhone (Continuity Camera) lands in the Hearthbox Inbox as a PDF.
public enum ScanImport {
    /// "Scan 2026-12-10 at 16.40.12.pdf" (or "Photo …" for a photo taken with the iPhone).
    public static func fileName(photo: Bool = false, date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(photo ? "Photo" : "Scan") \(f.string(from: date)).pdf"
    }

    /// Where the scan is saved: in the inbox, never over a file.
    public static func destination(inbox: String, photo: Bool = false, date: Date = Date()) -> String {
        FileMover.freePath((inbox as NSString).appendingPathComponent(fileName(photo: photo, date: date)))
    }

    /// True when the inbox is not inside a folder Hearthbox already looks after, so it has to be
    /// added (as a Documents folder) for its scans to be read and suggested in To sort.
    public static func inboxNeedsAdding(_ inbox: String, roots: [String]) -> Bool {
        !roots.contains { inbox == $0 || inbox.hasPrefix($0 + "/") }
    }

    /// What Continuity Camera can hand over, best first.
    public static let pdfType = "com.adobe.pdf"
    public static let imageTypes = ["public.jpeg", "public.heic", "public.png", "public.tiff"]
}
