import XCTest
@testable import OrganizerCore

/// Phase 3: the Apple Photos library as a separate, read-only source.
final class ApplePhotosTests: XCTestCase {
    let when = Date(timeIntervalSince1970: 1_700_000_000)

    func testStoreKeepsAssetsApartFromFilesAndKeepsHashesOfUnchangedAssets() throws {
        let index = try FileIndex.inMemory()
        XCTAssertGreaterThanOrEqual(index.schemaVersion, 7)
        let store = ApplePhotosStore(index: index)
        let a = ApplePhotoAsset(id: "A/L0/001", created: when, latitude: 12.9, longitude: 77.6, favorite: true,
                                pixelWidth: 4032, pixelHeight: 3024)
        let v = ApplePhotoAsset(id: "B/L0/001", created: when, isVideo: true, pixelWidth: 1920, pixelHeight: 1080, duration: 12)
        try store.save([a, v], seen: when)
        XCTAssertEqual(try index.count(), 0, "Photos items never enter the files table")
        XCTAssertEqual(try store.count(), 2)
        XCTAssertEqual(try store.needingHash(limit: 10), ["A/L0/001"], "videos are not hashed")

        try store.setHash(0xABCD, for: a.id)
        XCTAssertEqual(try store.pendingHashCount(), 0)
        // The same asset seen again keeps its hash and size; an edited one (new size) loses the hash.
        var again = a; again.size = 0
        try store.save([again, v], seen: when.addingTimeInterval(10))
        XCTAssertEqual(try store.all().first { $0.id == a.id }?.perceptualHash, 0xABCD)
        var edited = a; edited.pixelWidth = 2000; edited.pixelHeight = 1500
        try store.save([edited], seen: when.addingTimeInterval(20))
        XCTAssertNil(try store.all().first { $0.id == a.id }?.perceptualHash)

        // A thumbnail that is not on this Mac is not asked for again.
        try store.setHash(nil, for: a.id)
        XCTAssertEqual(try store.pendingHashCount(), 0)

        // Deleted in Photos.
        XCTAssertEqual(try store.removeUnseen(before: when.addingTimeInterval(15)), 1)
        XCTAssertEqual(try store.all().map(\.id), [a.id])
    }

    func photo(_ name: String, captured: Date?, w: Int = 4032, h: Int = 3024, hash: UInt64? = 0xFF00_FF00_FF00_FF00) -> IndexedFile {
        var f = IndexedFile(path: "/Users/me/Pictures/\(name)", root: "/Users/me", size: 1, modified: when, sha256: "x", kind: .photo,
                            captured: captured, pixelWidth: w, pixelHeight: h)
        f.perceptualHash = hash
        return f
    }

    func testAlreadyInPhotosNeedsDateSizeAndPictureToAgree() {
        let base: UInt64 = 0xFF00_FF00_FF00_FF00
        let assets = [
            ApplePhotoAsset(id: "match", created: when.addingTimeInterval(1), pixelWidth: 4032, pixelHeight: 3024, perceptualHash: base ^ 0b111),
            ApplePhotoAsset(id: "rotated", created: when.addingTimeInterval(100), pixelWidth: 3024, pixelHeight: 4032, perceptualHash: base),
            ApplePhotoAsset(id: "nohash", created: when.addingTimeInterval(200), pixelWidth: 4032, pixelHeight: 3024),
            ApplePhotoAsset(id: "video", created: when.addingTimeInterval(300), isVideo: true, pixelWidth: 4032, pixelHeight: 3024, perceptualHash: base),
        ]
        let files = [
            photo("a.jpg", captured: when),                                   // 1 s apart, 3 bits: match
            photo("b.jpg", captured: when.addingTimeInterval(100)),          // rotated size: match
            photo("c.jpg", captured: when.addingTimeInterval(5)),            // 4 s and 5 s away: no
            photo("d.jpg", captured: when, w: 1000, h: 750),                 // other size: no
            photo("e.jpg", captured: when, hash: ~base),                     // other picture: no
            photo("f.jpg", captured: when.addingTimeInterval(200)),          // asset without hash: no
            photo("g.jpg", captured: nil),                                   // no date: no
            photo("h.jpg", captured: when.addingTimeInterval(300)),          // only a video there: no
        ]
        let found = ApplePhotosMatching.alreadyInPhotos(files, assets: assets)
        XCTAssertEqual(found.map(\.file.name), ["a.jpg", "b.jpg"])
        XCTAssertEqual(found.map(\.assetID), ["match", "rotated"])
    }

    func testSearchMatchesDatesPlacesAndFavoritesOnly() {
        let a = ApplePhotoAsset(id: "1", created: when, latitude: 1, longitude: 1, favorite: true)
        let v = ApplePhotoAsset(id: "2", created: when, isVideo: true)
        let year = Calendar.current.component(.year, from: when)
        let inYear = SearchQuery.parse("\(year)")
        XCTAssertTrue(ApplePhotosMatching.matches(a, inYear, placeName: nil))
        XCTAssertFalse(ApplePhotosMatching.matches(a, SearchQuery.parse("\(year - 1)"), placeName: nil))
        XCTAssertTrue(ApplePhotosMatching.matches(a, SearchQuery.parse("goa"), placeName: "Goa, India"))
        XCTAssertFalse(ApplePhotosMatching.matches(a, SearchQuery.parse("goa"), placeName: nil))
        XCTAssertTrue(ApplePhotosMatching.matches(a, SearchQuery.parse("favorites"), placeName: nil))
        XCTAssertFalse(ApplePhotosMatching.matches(v, SearchQuery.parse("favorites"), placeName: nil))
        XCTAssertFalse(ApplePhotosMatching.matches(a, SearchFilters(kinds: [.document]), placeName: nil))
        XCTAssertTrue(ApplePhotosMatching.matches(v, SearchFilters(kinds: [.video]), placeName: nil))
        XCTAssertFalse(ApplePhotosMatching.matches(a, SearchFilters(people: ["Arjun"]), placeName: nil), "no faces from Photos")
        XCTAssertFalse(ApplePhotosMatching.matches(a, SearchFilters(), placeName: nil), "an empty search matches nothing")
    }

    func testReviewReasonForPhotosCopies() {
        XCTAssertEqual(ReviewShelf.reason(forRelativePath: "Already in Photos/Pictures/a.jpg", legacy: false), "Already in Photos")
    }
}
