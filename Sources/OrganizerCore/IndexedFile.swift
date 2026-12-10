import Foundation

/// One row of the library index.
public struct IndexedFile: Hashable, Identifiable, Sendable {
    public var id: String { path }

    public var path: String
    /// The user-chosen folder this file was found under.
    public var root: String
    public var size: Int64
    public var modified: Date
    public var sha256: String
    public var kind: FileKind
    /// When the photo was taken (from EXIF), if known.
    public var captured: Date?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var latitude: Double?
    public var longitude: Double?
    public var cameraModel: String?
    /// 64-bit perceptual "difference hash" for photos, used to find look-alike copies.
    public var perceptualHash: UInt64?
    /// The content is only in iCloud ("Optimize Mac Storage"): known from metadata, never read.
    public var inCloud: Bool

    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { url.lastPathComponent }
    /// Capture date when known, otherwise the file's modified date.
    public var bestDate: Date { captured ?? modified }
    public var pixelCount: Int { (pixelWidth ?? 0) * (pixelHeight ?? 0) }
    /// Path relative to its root folder, e.g. "2024/IMG_1.HEIC".
    public var relativePath: String {
        path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : name
    }

    public init(path: String, root: String, size: Int64, modified: Date, sha256: String,
                kind: FileKind, captured: Date? = nil, pixelWidth: Int? = nil, pixelHeight: Int? = nil,
                latitude: Double? = nil, longitude: Double? = nil, cameraModel: String? = nil,
                perceptualHash: UInt64? = nil, inCloud: Bool = false) {
        self.path = path
        self.root = root
        self.size = size
        self.modified = modified
        self.sha256 = sha256
        self.kind = kind
        self.captured = captured
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.latitude = latitude
        self.longitude = longitude
        self.cameraModel = cameraModel
        self.perceptualHash = perceptualHash
        self.inCloud = inCloud
    }
}
