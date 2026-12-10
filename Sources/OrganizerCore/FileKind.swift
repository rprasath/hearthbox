import Foundation

/// Broad category of a file, decided by its extension.
public enum FileKind: String, Codable, CaseIterable, Sendable {
    case photo
    case video
    case document
    case other

    static let photoExtensions: Set<String> = [
        "jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "gif", "bmp", "webp",
        // Camera RAW formats
        "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "srw", "pef"
    ]
    static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "avi", "mkv", "3gp", "mts", "m2ts"
    ]
    static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "txt", "rtf", "rtfd", "md", "pages", "odt",
        "xls", "xlsx", "csv", "numbers", "ppt", "pptx", "key"
    ]

    public init(fileExtension ext: String) {
        let e = ext.lowercased()
        if Self.photoExtensions.contains(e) { self = .photo }
        else if Self.videoExtensions.contains(e) { self = .video }
        else if Self.documentExtensions.contains(e) { self = .document }
        else { self = .other }
    }
}
