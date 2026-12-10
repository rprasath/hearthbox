import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import OrganizerCore

final class ThumbnailStoreTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("thumbs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("photos"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// Writes a real JPEG of the given size and returns it as an indexed photo.
    func photo(_ name: String, w: Int = 2000, h: Int = 1500, modified: Date = Date(timeIntervalSince1970: 1_700_000_000)) throws -> IndexedFile {
        let url = dir.appendingPathComponent("photos/\(name)")
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return IndexedFile(path: url.path, root: dir.path, size: size, modified: modified, sha256: "", kind: .photo)
    }

    var store: ThumbnailStore { ThumbnailStore(directory: dir.appendingPathComponent("Thumbnails")) }

    func testKeyChangesWithPathSizeAndModifiedDate() {
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        let k = ThumbnailStore.key(path: "/a.jpg", size: 10, modified: d)
        XCTAssertEqual(k, ThumbnailStore.key(path: "/a.jpg", size: 10, modified: d))
        XCTAssertEqual(k.count, 64)
        XCTAssertNotEqual(k, ThumbnailStore.key(path: "/b.jpg", size: 10, modified: d))
        XCTAssertNotEqual(k, ThumbnailStore.key(path: "/a.jpg", size: 11, modified: d))
        XCTAssertNotEqual(k, ThumbnailStore.key(path: "/a.jpg", size: 10, modified: d.addingTimeInterval(1)))
        // Two sizes of one photo live side by side under the key's first two hex characters.
        let s = store
        XCTAssertEqual(s.url(forKey: k, size: .grid).lastPathComponent, "\(k)-grid.jpg")
        XCTAssertEqual(s.url(forKey: k, size: .grid).deletingLastPathComponent().lastPathComponent, String(k.prefix(2)))
        XCTAssertNotEqual(s.url(forKey: k, size: .grid), s.url(forKey: k, size: .large))
    }

    func testSizeChoice() {
        XCTAssertEqual(ThumbnailSize.fitting(pixels: 260), .grid)
        XCTAssertEqual(ThumbnailSize.fitting(pixels: 700), .large)
        XCTAssertNil(ThumbnailSize.fitting(pixels: 2400))
    }

    func testGeneratesOnceThenReadsFromDisk() throws {
        let p = try photo("a.jpg")
        let s = store
        XCTAssertNil(s.cached(p, size: .grid))
        let img = try XCTUnwrap(s.image(p, size: .grid))
        XCTAssertEqual(max(img.width, img.height), ThumbnailSize.grid.maxPixel)
        XCTAssertTrue(s.has(p, size: .grid))
        XCTAssertFalse(s.has(p, size: .large))

        // Remove the original: the cached copy is still served.
        try FileManager.default.removeItem(atPath: p.path)
        XCTAssertNotNil(s.cached(p, size: .grid))
        XCTAssertNil(s.generate(p, size: .large), "no original, no new thumbnail")
    }

    func testEditedFileGetsNewThumbnailAndOldOneIsPruned() throws {
        let p = try photo("a.jpg")
        let s = store
        s.generate(p, size: .grid)
        var edited = p
        edited.modified = p.modified.addingTimeInterval(60)
        XCTAssertFalse(s.has(edited, size: .grid), "an edited file must not reuse the old thumbnail")
        s.generate(edited, size: .grid)
        XCTAssertEqual(s.entries().count, 2)
        XCTAssertEqual(s.prune(keeping: [edited]), 1)
        XCTAssertTrue(s.has(edited, size: .grid))
        XCTAssertFalse(s.has(p, size: .grid))
    }

    func testFilesLeavingTheIndexAreCleanedUp() throws {
        let a = try photo("a.jpg"), b = try photo("b.jpg")
        let index = try FileIndex.inMemory()
        try index.upsert(a); try index.upsert(b)
        let s = store
        for p in [a, b] { s.generate(p, size: .grid); s.generate(p, size: .large) }
        XCTAssertEqual(s.entries().count, 4)
        try index.remove(path: b.path)
        s.maintain(index: index)
        XCTAssertEqual(s.entries().count, 2)
        XCTAssertTrue(s.has(a, size: .grid) && s.has(a, size: .large))
        XCTAssertFalse(s.has(b, size: .grid) || s.has(b, size: .large))
        // The originals are never touched.
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
    }

    func testTrimRemovesLeastRecentlyUsedFirst() throws {
        var s = store
        let photos = try (0..<5).map { try photo("p\($0).jpg") }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for (i, p) in photos.enumerated() {
            s.generate(p, size: .grid)
            // p0 was used longest ago, p4 most recently.
            try FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(Double(i) * 100)],
                                                  ofItemAtPath: s.url(for: p, size: .grid).path)
        }
        let each = s.entries().map(\.bytes).max() ?? 1
        XCTAssertEqual(s.trim(), 0, "under the limit: nothing trimmed")

        s.limitBytes = each * 3   // room for 3; trim goes down to 90%, so 2 stay
        XCTAssertGreaterThan(s.trim(), 0)
        let left = Set(photos.filter { s.has($0, size: .grid) }.map(\.name))
        XCTAssertLessThanOrEqual(s.totalBytes(), s.limitBytes / 10 * 9)
        XCTAssertTrue(left.isSubset(of: ["p2.jpg", "p3.jpg", "p4.jpg"]), "oldest-used go first, kept: \(left)")
        XCTAssertTrue(left.contains("p4.jpg"))
    }

    func testReadingMarksAsRecentlyUsed() throws {
        let p = try photo("a.jpg")
        let s = store
        s.generate(p, size: .grid)
        let u = s.url(for: p, size: .grid)
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: u.path)
        _ = s.cached(p, size: .grid)
        let used = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date)
        XCTAssertGreaterThan(used, old.addingTimeInterval(3600))
    }

    func testPregeneratorMakesGridThumbnailsAndResumes() throws {
        let index = try FileIndex.inMemory()
        let photos = try (0..<5).map { try photo("p\($0).jpg") }
        for p in photos { try index.upsert(p) }
        let s = store
        s.generate(photos[0], size: .grid)   // already there from an earlier run

        let pre = ThumbnailPregenerator(store: s, index: index)
        XCTAssertEqual(pre.remaining().total, 5)
        XCTAssertEqual(pre.remaining().done, 1)
        XCTAssertEqual(pre.step(limit: 3), 3)
        XCTAssertEqual(pre.step(limit: 3), 1)
        XCTAssertEqual(pre.step(limit: 3), 0)
        XCTAssertTrue(photos.allSatisfy { s.has($0, size: .grid) })
        XCTAssertFalse(photos.contains { s.has($0, size: .large) }, "large thumbnails are made on demand only")

        // A new run looks at the disk again and finds nothing to do.
        XCTAssertEqual(ThumbnailPregenerator(store: s, index: index).step(limit: 10), 0)
    }

    func testPregeneratorStopsWhenCacheIsFull() throws {
        let index = try FileIndex.inMemory()
        let a = try photo("a.jpg"), b = try photo("b.jpg")
        try index.upsert(a); try index.upsert(b)
        var s = store
        s.generate(a, size: .large)
        s.limitBytes = 1
        XCTAssertEqual(ThumbnailPregenerator(store: s, index: index).step(limit: 10), 0)
        XCTAssertFalse(s.has(b, size: .grid))
    }
}
