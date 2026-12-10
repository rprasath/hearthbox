import CoreGraphics
import Foundation
import ImageIO

/// What we read from a photo's header (EXIF/GPS/TIFF) without decoding the full image.
public struct PhotoMetadata: Sendable {
    public var captured: Date?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var latitude: Double?
    public var longitude: Double?
    public var cameraModel: String?

    public static func read(from url: URL) -> PhotoMetadata {
        var m = PhotoMetadata()
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return m }

        m.pixelWidth = props[kCGImagePropertyPixelWidth] as? Int
        m.pixelHeight = props[kCGImagePropertyPixelHeight] as? Int
        // Swap for rotated photos so width/height match what people see.
        if let o = props[kCGImagePropertyOrientation] as? Int, (5...8).contains(o) {
            swap(&m.pixelWidth, &m.pixelHeight)
        }

        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let dateString = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (exif?[kCGImagePropertyExifDateTimeDigitized] as? String)
            ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
        m.captured = dateString.flatMap(Self.parseExifDate)
        m.cameraModel = tiff?[kCGImagePropertyTIFFModel] as? String

        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
           let lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            m.latitude = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -lat : lat
            m.longitude = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lon : lon
        }
        return m
    }

    /// EXIF dates look like "2024:12:22 18:14:05" in the camera's local time.
    public static func parseExifDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: String(s.prefix(19)))
    }

    /// Small decoded thumbnail, used for hashing and for the grid.
    public static func thumbnail(of url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

/// Perceptual "difference hash": a 64-bit summary of how a photo looks. The same photo
/// saved at another size or quality gets a hash that differs in only a few bits.
public enum PerceptualHash {
    public static func dHash(of url: URL) -> UInt64? {
        guard let thumb = PhotoMetadata.thumbnail(of: url, maxPixel: 256) else { return nil }
        return dHash(of: thumb)
    }

    public static func dHash(of image: CGImage) -> UInt64? {
        let w = 9, h = 8
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        return dHash(grayscale9x8: pixels)
    }

    /// Bit i is set when pixel (x, y) is brighter than its right neighbour.
    public static func dHash(grayscale9x8 p: [UInt8]) -> UInt64 {
        var hash: UInt64 = 0
        var bit: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 {
                if p[y * 9 + x] > p[y * 9 + x + 1] { hash |= (1 << bit) }
                bit += 1
            }
        }
        return hash
    }

    public static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }
}
