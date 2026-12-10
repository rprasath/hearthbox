import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import OrganizerCore

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.locale = Locale(identifier: "en_US")
    return c
}()

private func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0, _ s: Int = 0) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
}

private func media(_ name: String, kind: FileKind = .photo, date: Date, size: Int64 = 1000, w: Int = 4000, h: Int = 3000,
                   lat: Double? = nil, lon: Double? = nil, sha: String = UUID().uuidString) -> IndexedFile {
    IndexedFile(path: "/r/\(name)", root: "/r", size: size, modified: date, sha256: sha, kind: kind, captured: date,
                pixelWidth: w, pixelHeight: h, latitude: lat, longitude: lon)
}

// MARK: Step 2: browsing model

final class BrowseTests: XCTestCase {
    let items = [
        media("a.jpg", date: day(2023, 3, 1)), media("b.jpg", date: day(2024, 11, 2)),
        media("c.mov", kind: .video, date: day(2024, 12, 21)), media("d.jpg", date: day(2024, 12, 21, 18)),
        media("e.jpg", date: day(2024, 12, 25))
    ]

    func testYearsMonthsDaysSections() {
        let years = PhotoBrowser.sections(items, level: .years, calendar: utc)
        XCTAssertEqual(years.map(\.title), ["2024", "2023"])
        XCTAssertEqual(years[0].subtitle, "3 photos · 1 video")
        XCTAssertEqual(years[0].drill, .months(year: 2024))

        let months = PhotoBrowser.sections(items, level: .months(year: 2024), calendar: utc) { y, m in
            y == 2024 && m == 12 ? ["Goa trip", "Christmas"] : []
        }
        XCTAssertEqual(months.map(\.title), ["December 2024", "November 2024"])
        XCTAssertEqual(months[0].subtitle, "Goa trip and 1 more · 2 photos · 1 video")
        XCTAssertEqual(months[0].items.map(\.name), ["c.mov", "d.jpg", "e.jpg"], "oldest first inside a section")
        XCTAssertEqual(months[0].drill, .days(year: 2024, month: 12))

        let days = PhotoBrowser.sections(items, level: .days(year: 2024, month: 12), calendar: utc)
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(days[0].items.map(\.name), ["e.jpg"])
        XCTAssertEqual(days[1].items.map(\.name), ["c.mov", "d.jpg"])

        XCTAssertEqual(PhotoBrowser.sections(items, level: .all, calendar: utc).first?.items.count, 5)
        XCTAssertEqual(PhotoBrowser.sections(items, level: .months(year: nil), calendar: utc).count, 3)
    }

    func testDrillingAndBackCrumb() {
        XCTAssertNil(BrowseLevel.years.parent)
        XCTAssertEqual(BrowseLevel.months(year: 2024).parent, .years)
        XCTAssertEqual(BrowseLevel.days(year: 2024, month: 12).parent, .months(year: 2024))
        XCTAssertNil(BrowseLevel.months(year: nil).parent, "the Months tab itself has no back")
        XCTAssertEqual(BrowseLevel.months(year: 2024).crumb(calendar: utc), "2024 · Months")
        XCTAssertEqual(BrowseLevel.days(year: 2024, month: 12).tab, .days)
    }

    func testYearCardsUseBestPhotoAndTopPlaces() {
        let x = media("x.jpg", date: day(2024, 1, 1), w: 100, h: 100, lat: 13.08, lon: 80.27)
        let y = media("y.jpg", date: day(2024, 2, 1), w: 9000, h: 9000, lat: 15.49, lon: 73.82)
        let z = media("z.jpg", date: day(2024, 3, 1), w: 100, h: 100, lat: 13.08, lon: 80.27)
        let places = ["/r/x.jpg": "Chennai", "/r/z.jpg": "Chennai", "/r/y.jpg": "Goa"]
        // No scores: the biggest photo is the cover.
        var cards = PhotoBrowser.yearCards([x, y, z], placeOf: { places[$0.path] }, calendar: utc)
        XCTAssertEqual(cards.first?.cover.name, "y.jpg")
        XCTAssertEqual(cards.first?.topPlaces, ["Chennai", "Goa"])
        XCTAssertEqual(cards.first?.subtitle, "3 photos · Chennai, Goa")
        // With scores, the best-scored photo wins.
        cards = PhotoBrowser.yearCards([x, y, z], score: { $0.name == "z.jpg" ? 0.9 : 0.1 }, calendar: utc)
        XCTAssertEqual(cards.first?.cover.name, "z.jpg")
        // A big screenshot is never the cover when there is a real photo.
        let shot = media("Screenshot 2024-05-01 at 10.00.00.png", date: day(2024, 5, 1), w: 9999, h: 9999)
        XCTAssertEqual(PhotoBrowser.yearCards([x, shot], calendar: utc).first?.cover.name, "x.jpg")
        // Nor a photo of a document.
        XCTAssertEqual(PhotoBrowser.yearCards([x, y], isUtility: { $0.name == "y.jpg" }, calendar: utc).first?.cover.name, "x.jpg")
    }

    func testZoomColumnsPinchAndAnchor() {
        var z = GridZoom(columns: 7)
        z.zoomIn(); XCTAssertEqual(z.columns, 6)
        z.set(1); XCTAssertEqual(z.columns, 3, "never fewer than 3 per row")
        z.zoomIn(); XCTAssertEqual(z.columns, 3)
        z.set(40); XCTAssertEqual(z.columns, 15, "never more than 15")
        XCTAssertEqual(GridZoom.columns(start: 8, magnification: 1), 4, "pinching out to twice the size halves columns")
        XCTAssertEqual(GridZoom.columns(start: 8, magnification: -0.5), 15)
        XCTAssertEqual(GridZoom(columns: 4).cellSide(width: 412, gap: 4), 100)
        // The item under the pointer stays under it: it was 30% down a 100-pt cell at y=1000.
        let y = GridZoom.anchoredOffset(scrollY: 800, itemY: 970, pointerY: 1000, newItemY: 2000, oldSide: 100, newSide: 200)
        XCTAssertEqual(y, 800 + (2000 + 0.3 * 200 - 1000), accuracy: 0.001)
    }

    func testCollapsedSectionsShowOneRow() {
        XCTAssertEqual(SectionCollapse.visibleCount(total: 214, collapsed: true, columns: 7), 7)
        XCTAssertEqual(SectionCollapse.visibleCount(total: 214, collapsed: false, columns: 7), 214)
        XCTAssertEqual(SectionCollapse.visibleCount(total: 3, collapsed: true, columns: 7), 3)
        XCTAssertTrue(SectionCollapse.needsShowAll(total: 214, collapsed: true, columns: 7))
        XCTAssertFalse(SectionCollapse.needsShowAll(total: 5, collapsed: true, columns: 7))
    }

    func testScrubberMarksAndJump() {
        let labels = (2010...2024).reversed().map(String.init)
        let marks = Scrubber.marks(labels, maxMarks: 8)
        XCTAssertEqual(marks.first?.label, "2024")
        XCTAssertEqual(marks.last?.label, "2010")
        XCTAssertLessThanOrEqual(marks.count, 8)
        XCTAssertEqual(Scrubber.section(at: 0, count: 15), 0)
        XCTAssertEqual(Scrubber.section(at: 1, count: 15), 14)
        XCTAssertEqual(Scrubber.section(at: 0.5, count: 10), 5)
        XCTAssertNil(Scrubber.section(at: 0.5, count: 0))
        let months = PhotoBrowser.sections(items, level: .months(year: nil), calendar: utc)
        XCTAssertEqual(Scrubber.shortLabels(months, calendar: utc), ["Dec", "Nov", "2023"])
    }

    func testFilterBar() {
        let fav: Set = ["/r/b.jpg"]
        let shot = media("Screenshot 2024-01-01 at 10.00.00.png", date: day(2024, 1, 1))
        let all = items + [shot]
        XCTAssertEqual(all.filter { MediaFilter.videos.includes($0, favourites: fav) }.map(\.name), ["c.mov"])
        XCTAssertEqual(all.filter { MediaFilter.favourites.includes($0, favourites: fav) }.map(\.name), ["b.jpg"])
        XCTAssertEqual(all.filter { MediaFilter.screenshots.includes($0, favourites: fav, utility: ["/r/a.jpg"]) }.map(\.name),
                       ["a.jpg", "Screenshot 2024-01-01 at 10.00.00.png"])
        XCTAssertEqual(all.filter { MediaFilter.photos.includes($0, favourites: fav) }.count, 5)
    }
}

// MARK: Version 4 database

final class MigrationV4Tests: XCTestCase {
    func testUpgradesVersion3IndexAndKeepsEverything() throws {
        let data = TempDir()
        let path = data.url.appendingPathComponent("index.sqlite").path
        do {
            // A version 3 index, made by the previous release.
            let v3 = try FileIndex(path: path)
            try v3.upsert(media("a.jpg", date: day(2024, 1, 1)))
            _ = try v3.saveProfile(FamilyProfile(name: "Amma"))
            for t in ["favourites", "media_info", "shot_scores", "stacks", "stack_keep", "face_family", "person_flags",
                      "albums", "album_items", "places"] {
                try v3.db.execute("DROP TABLE \(t)")
            }
            try v3.db.execute("PRAGMA user_version=3")
        }
        let index = try FileIndex(path: path)
        XCTAssertEqual(index.schemaVersion, FileIndex.currentSchemaVersion)  // upgraded all the way
        XCTAssertEqual(try index.count(), 1)
        XCTAssertEqual(try index.profiles().map(\.name), ["Amma"])
        XCTAssertEqual(try index.favourites(), [])
        XCTAssertEqual(try ShotStore(index: index).pendingCount(), 1)
    }

    func testFavouritesAlbumsAndScoresFollowMovesAndRemovals() throws {
        let index = try FileIndex.inMemory()
        let a = media("a.jpg", date: day(2024, 1, 1))
        try index.upsert(a)
        try index.setFavourite(true, paths: [a.path])
        let album = try index.createAlbum("Goa")
        try index.addToAlbum(album, paths: [a.path, a.path])
        try ShotStore(index: index).save(ShotAnalysis(aesthetics: 0.5), for: a)

        try index.move(from: a.path, to: "/r/2024/a.jpg")
        XCTAssertEqual(try index.favourites(), ["/r/2024/a.jpg"])
        XCTAssertEqual(try index.albums().first?.paths, ["/r/2024/a.jpg"])
        XCTAssertEqual(try ShotStore(index: index).scores()["/r/2024/a.jpg"]?.aesthetics, 0.5)

        try index.remove(path: "/r/2024/a.jpg")
        XCTAssertEqual(try index.favourites(), [])
        XCTAssertEqual(try index.albums().first?.paths, [])
        XCTAssertTrue(try ShotStore(index: index).scores().isEmpty)
        try index.deleteAlbum(album)
        XCTAssertTrue(try index.albums().isEmpty)
    }

    func testVideoDurationsQueue() throws {
        let index = try FileIndex.inMemory()
        let v = media("v.mov", kind: .video, date: day(2024, 1, 1))
        try index.upsert(v)
        XCTAssertEqual(try index.videosNeedingDuration(limit: 5).map(\.name), ["v.mov"])
        try index.setDuration(42, for: v)
        XCTAssertTrue(try index.videosNeedingDuration(limit: 5).isEmpty)
        XCTAssertEqual(try index.durations()[v.path], 42)
    }
}

// MARK: Step 4: similar shots

struct FakeShotAnalyzer: ShotAnalyzing {
    var results: [String: ShotAnalysis]
    func analyze(_ url: URL, wantFeature: Bool) throws -> ShotAnalysis {
        var a = results[url.lastPathComponent] ?? ShotAnalysis()
        if !wantFeature { a.feature = nil }
        return a
    }
}

final class ShotTests: XCTestCase {
    func feature(_ base: Float, _ jitter: Float = 0) -> [Float] { (0..<8).map { _ in base } + [jitter] }

    func testStacksNeedTimeAndLookAlike() {
        let t = day(2024, 12, 22, 10)
        let photos = [
            media("b1.jpg", date: t), media("b2.jpg", date: t.addingTimeInterval(10)), media("b3.jpg", date: t.addingTimeInterval(40)),
            // Same time, different scene.
            media("other.jpg", date: t.addingTimeInterval(50)),
            // Looks like the burst but three minutes later.
            media("later.jpg", date: t.addingTimeInterval(240)),
            // An exact copy of b1: duplicates, not a stack member.
            IndexedFile(path: "/r/copy.jpg", root: "/r", size: 1, modified: t, sha256: "same", kind: .photo, captured: t)
        ]
        var withSha = photos
        withSha[0].sha256 = "same"
        let features = ["/r/b1.jpg": feature(0), "/r/b2.jpg": feature(0, 0.2), "/r/b3.jpg": feature(0, 0.3),
                        "/r/other.jpg": feature(1), "/r/later.jpg": feature(0), "/r/copy.jpg": feature(0)]
        let stacks = ShotStacks.group(withSha, features: features)
        XCTAssertEqual(stacks, [["/r/b1.jpg", "/r/b2.jpg", "/r/b3.jpg"]])
        XCTAssertEqual(ShotStacks.candidates(photos), Set(["/r/b1.jpg", "/r/b2.jpg", "/r/b3.jpg", "/r/other.jpg", "/r/copy.jpg"]))
    }

    func testOddFrameDoesNotSplitABurst() {
        // a, b, d, e look alike; c (5 s after b) is blurry: 0.55 away, inside the burst bar but
        // outside the normal one, and far from d and e. Measured on real Vision feature prints of test bursts.
        let t = day(2025, 5, 3, 17)
        let photos = ["a", "b", "c", "d", "e"].enumerated().map { i, n in media("\(n).jpg", date: t.addingTimeInterval(Double(i) * 9)) }
        let f = ["/r/a.jpg": feature(0), "/r/b.jpg": feature(0, 0.05), "/r/c.jpg": feature(0, 0.55),
                 "/r/d.jpg": feature(0, -0.15), "/r/e.jpg": feature(0, -0.12)]
        XCTAssertEqual(ShotStacks.group(photos, features: f), [["/r/a.jpg", "/r/b.jpg", "/r/c.jpg", "/r/d.jpg", "/r/e.jpg"]])
        // A minute apart, the same blurry frame is not similar enough.
        let spread = ["a", "b", "c"].enumerated().map { i, n in media("\(n).jpg", date: t.addingTimeInterval(Double(i) * 60)) }
        XCTAssertEqual(ShotStacks.group(spread, features: f), [["/r/a.jpg", "/r/b.jpg"]])
    }

    func testRankingPicksBestAndExplainsWhy() {
        let shots = [
            ShotScore(path: "/r/blurry.jpg", analysis: ShotAnalysis(aesthetics: 0.4, sharpness: 50, faceQuality: 0.6, faces: 2)),
            ShotScore(path: "/r/best.jpg", analysis: ShotAnalysis(aesthetics: 0.5, sharpness: 100, faceQuality: 0.8, faces: 2)),
            ShotScore(path: "/r/eyes.jpg", analysis: ShotAnalysis(aesthetics: 0.6, sharpness: 95, faceQuality: 0.7, faces: 2,
                                                                  eyesClosed: [CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)]))
        ]
        let pixels = ["/r/blurry.jpg": 12_000_000, "/r/best.jpg": 12_000_000, "/r/eyes.jpg": 12_000_000]
        let ranked = ShotRanking.rank(shots, pixels: pixels, eyesClosedNames: ["/r/eyes.jpg": ["Amma"]])
        XCTAssertEqual(ranked.first?.path, "/r/best.jpg", "closed eyes outweigh a slightly better score")
        XCTAssertEqual(ranked[0].reasonText, "Sharpest · everyone's eyes open · 12 MP")
        let why = Dictionary(uniqueKeysWithValues: ranked.map { ($0.path, $0.reasons) })
        XCTAssertEqual(why["/r/eyes.jpg"], ["Eyes closed: Amma"])
        XCTAssertEqual(why["/r/blurry.jpg"], ["Slightly blurry"])
        // Keep several: the user's ticks win over the suggestion.
        XCTAssertEqual(ShotRanking.kept(ranked, choices: [:]), ["/r/best.jpg"])
        XCTAssertEqual(ShotRanking.kept(ranked, choices: ["/r/eyes.jpg": true]), ["/r/best.jpg", "/r/eyes.jpg"])
        XCTAssertEqual(ShotRanking.kept(ranked, choices: ["/r/best.jpg": false, "/r/eyes.jpg": true]), ["/r/eyes.jpg"])
    }

    func testSharpnessFindsBlur() throws {
        // A checkerboard is sharp; the same board blurred is not.
        let w = 64, h = 64
        let sharp: [UInt8] = (0..<(w * h)).map { (i: Int) -> UInt8 in
            let cell: Int = (i % w) / 4 + (i / w) / 4
            return cell % 2 == 0 ? 0 : 255
        }
        var soft = sharp
        for y in 1..<(h - 1) { for x in 1..<(w - 1) {
            let offsets: [Int] = [-w - 1, -w, -w + 1, -1, 0, 1, w - 1, w, w + 1]
            var s = 0
            for o in offsets { s += Int(sharp[y * w + x + o]) }
            soft[y * w + x] = UInt8(s / 9)
        } }
        let a = Sharpness.laplacianVariance(gray: sharp, width: w, height: h)
        let b = Sharpness.laplacianVariance(gray: soft, width: w, height: h)
        XCTAssertGreaterThan(a, b * 2)
        XCTAssertEqual(Sharpness.laplacianVariance(gray: [UInt8](repeating: 7, count: 100), width: 10, height: 10), 0)
    }

    func testFeatureCodingRoundTrip() {
        let v: [Float] = [0.25, -0.5, 1.0, 0.0001]
        let back = FeatureCoding.decode(FeatureCoding.encode(v))!
        XCTAssertEqual(back.count, 4)
        for (a, b) in zip(v, back) { XCTAssertEqual(a, b, accuracy: 0.001) }
        XCTAssertEqual(FeatureCoding.distance([0, 0], [3, 4]), 5)
        XCTAssertEqual(FeatureCoding.distance([0], [1, 2]), .infinity)
    }

    func testScannerScoresThenBuildsStacksOnce() throws {
        let index = try FileIndex.inMemory()
        let t = day(2024, 5, 3, 9)
        let names = ["s1.jpg", "s2.jpg", "solo.jpg"]
        for (i, n) in names.enumerated() {
            var f = media(n, date: t.addingTimeInterval(n == "solo.jpg" ? 3600 : Double(i * 5)))
            f.sha256 = "sha\(i)"
            try index.upsert(f)
        }
        let fake = FakeShotAnalyzer(results: [
            "s1.jpg": ShotAnalysis(aesthetics: 0.2, sharpness: 40, feature: feature(0)),
            "s2.jpg": ShotAnalysis(aesthetics: 0.7, sharpness: 90, feature: feature(0, 0.1)),
            "solo.jpg": ShotAnalysis(aesthetics: 0.1, isUtility: true, sharpness: 10, feature: feature(0))
        ])
        let store = ShotStore(index: index)
        let scanner = ShotScanner(store: store, analyzer: fake)
        XCTAssertEqual(try scanner.step(limit: 10), 3)
        XCTAssertNil(try store.scores()["/r/solo.jpg"]?.feature, "no neighbour in time: no feature print kept")
        XCTAssertNotNil(try store.scores()["/r/s1.jpg"]?.feature)
        XCTAssertEqual(try scanner.step(limit: 10), 1, "then stacks are built")
        XCTAssertEqual(Array(try store.stacks().values), [["/r/s2.jpg", "/r/s1.jpg"]], "best first")
        XCTAssertEqual(try scanner.step(limit: 10), 0, "nothing left")
        try store.setKeep(true, path: "/r/s1.jpg")
        XCTAssertEqual(try store.keepChoices(), ["/r/s1.jpg": true])
    }
}

// MARK: Step 5: free up space

final class FreeUpSpaceTests: XCTestCase {
    func testPhotosWithoutFamily() {
        let p = (1...5).map { media("p\($0).jpg", date: day(2024, 1, $0)) }
        func face(_ id: String, _ photo: Int, _ entity: String?) -> DetectedFace {
            DetectedFace(faceID: id, path: "/r/p\(photo).jpg", entityID: entity, bounds: .zero)
        }
        let faces = [face("f1", 1, "stranger"), face("f2", 2, "stranger"), face("f3", 2, "amma"),
                     face("f4", 3, "friend"), face("f5", 4, nil)]
        let groups = FaceGroups.resolve(faces: faces, assignments: ["f3": 7], exclusions: [])
        var marks = FamilyMarks()
        // p1: only a stranger → in. p2: stranger + Amma (named = family) → out. p3: friend → in.
        // p4: a face not grouped yet → out. p5: no faces → never in.
        XCTAssertEqual(FreeUpSpace.withoutFamily(p, faces: faces, groups: groups, marks: marks).map(\.name).sorted(), ["p1.jpg", "p3.jpg"])
        // Marking the friend's group as family takes p3 out.
        marks.faces.insert("f4")
        XCTAssertEqual(FreeUpSpace.withoutFamily(p, faces: faces, groups: groups, marks: marks).map(\.name), ["p1.jpg"])
        // A named person marked "not family" counts as not family.
        marks.people[7] = false
        XCTAssertEqual(FreeUpSpace.withoutFamily(p, faces: faces, groups: groups, marks: marks).map(\.name).sorted(), ["p1.jpg", "p2.jpg"])
        let unknown = FreeUpSpace.unknownPeople(in: p, groups: groups, marks: FamilyMarks())
        XCTAssertEqual(unknown.first?.group.entityIDs, ["stranger"])
        XCTAssertEqual(unknown.first?.photos, 2)
    }

    func testFamilyMarksPersist() throws {
        let index = try FileIndex.inMemory()
        let store = FaceStore(index: index)
        let g = FaceGroup(id: "ex", personID: nil, entityIDs: ["x"],
                          faces: [DetectedFace(faceID: "a", path: "/p", entityID: "x", bounds: .zero),
                                  DetectedFace(faceID: "b", path: "/q", entityID: "x", bounds: .zero)])
        XCTAssertFalse(try store.familyMarks().isFamily(g))
        try store.setFamily(true, group: g)
        XCTAssertTrue(try store.familyMarks().isFamily(g))
        let named = FaceGroup(id: "p3", personID: 3, entityIDs: [], faces: g.faces)
        XCTAssertTrue(try store.familyMarks().isFamily(named), "named people are family by default")
        try store.setFamily(false, group: named)
        XCTAssertFalse(try store.familyMarks().isFamily(named))
    }

    func testUtilityAndLargeVideos() {
        let shot = media("Screen Shot 2020-01-01.png", date: day(2020, 1, 1), size: 10)
        let receipt = media("IMG_1.jpg", date: day(2020, 1, 1), size: 20)
        let normal = media("IMG_2.jpg", date: day(2020, 1, 1), size: 30)
        XCTAssertEqual(FreeUpSpace.utility([shot, receipt, normal], utilityPaths: [receipt.path]).map(\.name),
                       ["IMG_1.jpg", "Screen Shot 2020-01-01.png"])
        let big = media("big.mov", kind: .video, date: day(2020, 1, 1), size: 2_000_000_000)
        let bigger = media("bigger.mov", kind: .video, date: day(2020, 1, 1), size: 3_000_000_000)
        let small = media("small.mov", kind: .video, date: day(2020, 1, 1), size: 400_000_000)
        XCTAssertEqual(FreeUpSpace.largeVideos([big, small, bigger]).map(\.name), ["bigger.mov", "big.mov"])
    }

    func testReviewMovesNeverClash() {
        // Two photos with the same name from different folders get different places in Review.
        let a = IndexedFile(path: "/p/2023/IMG_1.jpg", root: "/p", size: 1, modified: Date(), sha256: "a", kind: .photo)
        let b = IndexedFile(path: "/p/2024/IMG_1.jpg", root: "/p", size: 1, modified: Date(), sha256: "b", kind: .photo)
        let moves = ReviewMoves.plan([a, b], reviewRoot: "/nonexistent/Review", folder: "Similar shots")
        XCTAssertEqual(moves.map(\.from), [a.path, b.path])
        XCTAssertEqual(moves.map(\.to), ["/nonexistent/Review/Similar shots/IMG_1.jpg", "/nonexistent/Review/Similar shots/IMG_1 (2).jpg"])
    }
}

// MARK: Step 6: memories and the timeline video

final class MemoriesTests: XCTestCase {
    func testChildrenAndAgeCaptions() {
        let now = day(2024, 12, 7)
        XCTAssertTrue(Memories.isChild(FamilyProfile(name: "Arjun", relationship: "Son"), now: now, calendar: utc))
        XCTAssertTrue(Memories.isChild(FamilyProfile(name: "Meera", dateOfBirth: day(2018, 5, 1)), now: now, calendar: utc))
        XCTAssertFalse(Memories.isChild(FamilyProfile(name: "Amma", relationship: "Mother", dateOfBirth: day(1962, 3, 5)), now: now, calendar: utc))

        let birth = day(2021, 3, 10)
        XCTAssertEqual(Memories.ageCaption(birth: birth, at: day(2021, 3, 20), calendar: utc), "Newborn")
        XCTAssertEqual(Memories.ageCaption(birth: birth, at: day(2021, 4, 15), calendar: utc), "1 month")
        XCTAssertEqual(Memories.ageCaption(birth: birth, at: day(2021, 9, 15), calendar: utc), "6 months")
        XCTAssertEqual(Memories.ageCaption(birth: birth, at: day(2022, 3, 15), calendar: utc), "Age 1")
        XCTAssertEqual(Memories.ageCaption(birth: birth, at: day(2022, 9, 15), calendar: utc), "Age 1½")
        XCTAssertEqual(Memories.ageCaption(birth: birth, at: day(2024, 12, 15), calendar: utc), "Age 3¾")
        XCTAssertEqual(Memories.periodStarts(upTo: 50), [0, 1, 3, 6, 9, 12, 18, 24, 30, 36, 48])
    }

    func testGrowingUpPicksBestPhotoPerPeriod() {
        let child = FamilyProfile(id: 4, name: "Arjun", relationship: "Son", dateOfBirth: day(2021, 3, 10))
        let photos = [
            media("newborn-a.jpg", date: day(2021, 3, 12)), media("newborn-b.jpg", date: day(2021, 3, 20)),
            media("age1.jpg", date: day(2022, 4, 1)), media("age3.jpg", date: day(2024, 12, 15))
        ]
        let album = Memories.growingUp(child, photosOfChild: photos, score: { $0.name == "newborn-b.jpg" ? 0.9 : 0.1 },
                                       now: day(2024, 12, 7), calendar: utc)!
        XCTAssertEqual(album.title, "Arjun growing up")
        XCTAssertEqual(album.items.map(\.name), ["newborn-b.jpg", "age1.jpg", "age3.jpg"])
        XCTAssertEqual(album.captions["/r/newborn-b.jpg"]?.hasPrefix("Newborn · "), true)
        XCTAssertEqual(album.captions["/r/age3.jpg"]?.hasPrefix("Age 3¾ · "), true)
        XCTAssertNil(Memories.growingUp(FamilyProfile(name: "No DOB"), photosOfChild: photos, score: { _ in nil }))
    }

    func testTripsOnThisDayAndBestOf() {
        // Home is Chennai (most photos); five photos in Goa make a trip.
        var photos = (1...10).map { media("home\($0).jpg", date: day(2024, 6, $0), lat: 13.08, lon: 80.27) }
        photos += (0..<5).map { media("goa\($0).jpg", date: day(2024, 12, 22, 10 + $0), lat: 15.49, lon: 73.82) }
        let trips = Memories.trips(photos, placeName: { $0.name.hasPrefix("goa") ? "Goa" : nil })
        XCTAssertEqual(trips.map(\.title), ["Goa trip"])
        XCTAssertEqual(trips.first?.items.count, 5)
        XCTAssertGreaterThan(Memories.distanceKm((13.08, 80.27), (15.49, 73.82)), 600)

        let otd = Memories.onThisDay(photos + [media("old.jpg", date: day(2019, 6, 3))], now: day(2025, 6, 3), calendar: utc)
        XCTAssertEqual(Set(otd?.items.map(\.name) ?? []), ["home3.jpg", "old.jpg"])

        var scores: [String: ShotAnalysis] = [:]
        for (i, p) in photos.enumerated() { scores[p.path] = ShotAnalysis(aesthetics: Double(i) / 20, isUtility: i == 14) }
        let best = Memories.bestOf(year: 2024, photos, scores: scores, count: 12, calendar: utc)!
        XCTAssertEqual(best.items.count, 12)
        XCTAssertFalse(best.items.contains { $0.name == "goa4.jpg" }, "utility photos are left out")
        XCTAssertNil(Memories.bestOf(year: 2019, photos, scores: scores), "too few scored photos")
    }

    func testTimelinePlanDurationsAndCaptions() {
        let items = (0..<200).map { (file: media("p\($0).jpg", date: day(2021, 1, 1).addingTimeInterval(Double($0) * 86_400)),
                                     caption: Optional("Day \($0)")) }
        let oneMinute = TimelinePlan.make(items, length: 60, includeClips: false)
        XCTAssertEqual(oneMinute.segments.count, 17)
        XCTAssertEqual(oneMinute.duration, 60, accuracy: 0.5)
        XCTAssertEqual(oneMinute.segments.first?.caption, "Day 0")
        XCTAssertTrue(zip(oneMinute.segments, oneMinute.segments.dropFirst()).allSatisfy { $0.start + $0.duration == $1.start })
        // Few photos: each shows at most 6 s, so the video is shorter.
        let few = TimelinePlan.make(Array(items.prefix(4)), length: 180, includeClips: false)
        XCTAssertEqual(few.duration, 24)
        // Clips are only used when asked, and last at most 4 s.
        let clip = (file: media("clip.mov", kind: .video, date: day(2021, 1, 2, 13)), caption: String?.none)
        XCTAssertFalse(TimelinePlan.make(Array(items.prefix(3)) + [clip], length: 60, includeClips: false).segments.contains { $0.isVideo })
        let withClip = TimelinePlan.make(Array(items.prefix(3)) + [clip], length: 60, includeClips: true)
        XCTAssertEqual(withClip.segments.first { $0.isVideo }?.duration, 4)
        XCTAssertEqual(withClip.segments.first { $0.isVideo }?.from, TimelinePlan.unit, "clips are not panned")
        // Ken Burns alternates zooming in and out.
        XCTAssertEqual(oneMinute.segments[0].from, TimelinePlan.unit)
        XCTAssertEqual(oneMinute.segments[1].to, TimelinePlan.unit)
        // Music fades out over the last 3 seconds.
        XCTAssertEqual(oneMinute.musicVolume(at: 10), 1)
        XCTAssertEqual(oneMinute.musicVolume(at: oneMinute.duration - 1.5), 0.5, accuracy: 0.01)
        XCTAssertEqual(oneMinute.segment(at: 5)?.index, 1)
    }

    func testRendersAShortVideo() async throws {
        let dir = TempDir()
        var files: [(file: IndexedFile, caption: String?)] = []
        for i in 0..<2 {
            let url = dir.url.appendingPathComponent("p\(i).jpg")
            let ctx = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(red: CGFloat(i), green: 0.4, blue: 0.6, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
            let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(d, ctx.makeImage()!, nil)
            CGImageDestinationFinalize(d)
            files.append((IndexedFile(path: url.path, root: dir.url.path, size: 1, modified: day(2024, 1, 1 + i), sha256: "",
                                      kind: .photo, captured: day(2024, 1, 1 + i)), "Age \(i)"))
        }
        let plan = TimelinePlan.make(files, length: 5, includeClips: false)
        var options = TimelineVideoMaker.Options()
        options.size = CGSize(width: 320, height: 180)
        options.fps = 10
        let out = dir.url.appendingPathComponent("Movies/timeline.mp4")
        try await TimelineVideoMaker(plan: plan, options: options).render(to: out)
        let asset = AVURLAsset(url: out)
        let seconds = try await asset.load(.duration).seconds
        XCTAssertEqual(seconds, plan.duration, accuracy: 0.3)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)

        // Cancelling removes the half-made file.
        let cancelled = dir.url.appendingPathComponent("Movies/cancelled.mp4")
        do {
            try await TimelineVideoMaker(plan: plan, options: options).render(to: cancelled, isCancelled: { true })
            XCTFail("should have been cancelled")
        } catch TimelineVideoMaker.Failure.cancelled {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))
    }
}

// MARK: Places

final class PlacesTests: XCTestCase {
    struct FakeNaming: PlaceNaming {
        let answer: String?
        func name(latitude: Double, longitude: Double) async throws -> (name: String, country: String?)? {
            answer.map { ($0, "India") }
        }
    }

    func testClustering() {
        let photos = [media("a.jpg", date: day(2024, 1, 1), lat: 13.08, lon: 80.27), media("b.jpg", date: day(2024, 1, 1), lat: 13.09, lon: 80.28),
                      media("c.jpg", date: day(2024, 1, 1), lat: 15.49, lon: 73.82), media("d.jpg", date: day(2024, 1, 1))]
        let wide = PlaceClusters.cluster(photos, cellDegrees: PlaceClusters.cellSize(forSpan: 40))
        XCTAssertEqual(wide.map(\.count), [2, 1], "Chennai's two photos make one pin; no location, no pin")
        XCTAssertEqual(wide[0].latitude, 13.085, accuracy: 0.0001)
        let close = PlaceClusters.cluster(photos, cellDegrees: 0.001)
        XCTAssertEqual(close.count, 3)
        XCTAssertEqual(PlaceClusters.key(latitude: 13.08, longitude: 80.27), "13.0,80.2")
        XCTAssertEqual(PlaceClusters.key(latitude: -33.86, longitude: 151.21), "-33.9,151.2")
    }

    func testNamesAreLookedUpOnceAndRateLimited() async throws {
        let index = try FileIndex.inMemory()
        for (i, p) in [(13.08, 80.27), (13.09, 80.28), (15.49, 73.82)].enumerated() {
            try index.upsert(media("p\(i).jpg", date: day(2024, 1, 1), lat: p.0, lon: p.1))
        }
        let store = PlaceStore(index: index)
        XCTAssertEqual(try store.pendingKeys(limit: 10).map(\.key), ["13.0,80.2", "15.4,73.8"], "busiest area first")
        let namer = PlaceNamer(store: store, naming: FakeNaming(answer: "Chennai"), minInterval: 100)
        let t = Date()
        let first = try await namer.step(now: t)
        XCTAssertEqual(first, 1)
        let tooSoon = try await namer.step(now: t.addingTimeInterval(1))
        XCTAssertEqual(tooSoon, 0, "waits between lookups")
        XCTAssertEqual(try store.pendingCount(), 1)
        let names = try store.names()
        XCTAssertEqual(names["13.0,80.2"], "Chennai")
        let photos = try index.files(kind: .photo)
        XCTAssertEqual(PlaceStore.list(photos, names: names).first?.name, "Chennai")
        XCTAssertEqual(PlaceStore.list(photos, names: names).first?.count, 2)
        // Nothing found still counts as looked up.
        let none = PlaceNamer(store: store, naming: FakeNaming(answer: nil), minInterval: 0)
        _ = try await none.step()
        XCTAssertEqual(try store.pendingCount(), 0)
    }
}
