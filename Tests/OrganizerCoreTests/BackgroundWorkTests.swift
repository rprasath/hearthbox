import XCTest
@testable import OrganizerCore

final class BackgroundWorkTests: XCTestCase {
    func run(_ s: BackgroundScheduler, round: Int, lane: BackgroundJob.Lane? = nil, busy: Set<BackgroundJob>) async -> [BackgroundJob] {
        var calls: [BackgroundJob] = []
        _ = await s.round(round, lane: lane) { job, _ in calls.append(job); return busy.contains(job) ? 1 : 0 }
        return calls
    }

    func testDocumentsFirstRunsPhotosOnlyWhenIdleOrEveryFewRounds() async {
        let s = BackgroundScheduler(priority: .documentsFirst)
        let busy: Set<BackgroundJob> = [.aiReading]
        let r1 = await run(s, round: 1, busy: busy)
        XCTAssertEqual(r1, [.fingerprintDocuments, .searchIndex, .aiReading, .documentText, .importantDates])
        let r4 = await run(s, round: 4, busy: busy)
        XCTAssertTrue(r4.contains(.thumbnails), "photos get a turn every 4th round")
        let idle = await run(s, round: 1, busy: [])
        XCTAssertTrue(idle.contains(.fingerprintMedia), "photos run when documents are idle")
        XCTAssertTrue(s.isBoosted(.aiReading)); XCTAssertFalse(s.isBoosted(.thumbnails))
    }

    func testPhotosFirstAndBalancedOrder() async {
        let p = await run(BackgroundScheduler(priority: .photosFirst), round: 1, busy: [.thumbnails])
        XCTAssertEqual(p.first, .fingerprintMedia)
        XCTAssertFalse(p.contains(.aiReading))
        let b = await run(BackgroundScheduler(priority: .balanced), round: 1, busy: [.fingerprintMedia])
        XCTAssertEqual(b.count, BackgroundJob.allCases.count - 1, "everything but place names (off) runs; fingerprints don't block")
        XCTAssertLessThan(b.firstIndex(of: .fingerprintMedia)!, b.firstIndex(of: .aiReading)!)
    }

    func testSwitchesSkipJobs() async {
        let s = BackgroundScheduler(off: [.faces, .fingerprints, .importantDates])
        let calls = await run(s, round: 1, busy: [])
        XCTAssertFalse(calls.contains(.faces)); XCTAssertFalse(calls.contains(.fingerprintDocuments))
        XCTAssertFalse(calls.contains(.importantDates)); XCTAssertTrue(calls.contains(.searchIndex))
    }

    func testFasterFallsBackToOneLane() {
        let s = BackgroundScheduler(speed: .faster)
        XCTAssertEqual(s.lanes(power: PowerState(onACPower: true)), 2)
        XCTAssertEqual(s.lanes(power: PowerState(onACPower: false)), 1)
        XCTAssertEqual(s.lanes(power: PowerState(onACPower: true, lowPowerMode: true)), 1)
        XCTAssertEqual(s.lanes(power: PowerState(onACPower: true, hot: true)), 1)
        XCTAssertEqual(BackgroundScheduler().lanes(power: PowerState(onACPower: true)), 1)
    }

    func testTwoLanesNeverShareAJob() async {
        let s = BackgroundScheduler(speed: .faster, lookUpPlaces: true)
        let d = Set(await run(s, round: 1, lane: .documents, busy: []))
        let p = Set(await run(s, round: 1, lane: .photos, busy: []))
        XCTAssertTrue(d.isDisjoint(with: p))
        XCTAssertEqual(d.union(p), Set(BackgroundJob.allCases))
    }
}
