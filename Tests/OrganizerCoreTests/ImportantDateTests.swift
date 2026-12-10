import XCTest
@testable import OrganizerCore

final class ImportantDateTests: XCTestCase {
    let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
    func extract(_ s: String, dayFirst: Bool = true) -> [(ImportantDate.Kind, Date)] {
        ImportantDateExtractor.extract(s, dayFirst: dayFirst, calendar: cal).map { ($0.kind, $0.date) }
    }
    func assertHas(_ found: [(ImportantDate.Kind, Date)], _ kind: ImportantDate.Kind, _ date: Date, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(found.contains { $0.0 == kind && $0.1 == date }, "missing \(kind) \(date) in \(found)", file: file, line: line)
    }

    func testPassport() {
        let f = extract("""
            REPUBLIC OF INDIA  PASSPORT  Passport No. K1234567
            Surname KUMAR  Given name ARJUN  Date of Birth 04/09/1985
            Date of Issue 12/03/2018  Date of Expiry 11/03/2028  Place of issue CHENNAI
            """)
        XCTAssertEqual(f.count, 1, "birth and issue dates are not important dates")
        assertHas(f, .expiry, day(2028, 3, 11))
        XCTAssertFalse(ImportantDateExtractor.extract("Passport No. K1234567 Date of Expiry 11/03/2028", calendar: cal)[0].context.contains("K1234567"))
    }

    func testInsurancePolicy() {
        let f = extract("""
            Star Health Family Floater. Policy Period: 01/04/2024 to 31/03/2025.
            Renewal date: 01 April 2025. Premium ₹24,500.
            """)
        assertHas(f, .expiry, day(2025, 3, 31))
        assertHas(f, .renewal, day(2025, 4, 1))
        XCTAssertFalse(f.contains { $0.1 == day(2024, 4, 1) }, "the start of the period is not a deadline")
    }

    func testCarRegistration() {
        let f = extract("Certificate of Registration. Date of Registration: 15-08-2019. Regn. Validity: 14-08-2034. Fitness valid upto 14-Aug-2034")
        assertHas(f, .validUntil, day(2034, 8, 14))
        XCTAssertFalse(f.contains { $0.1 == day(2019, 8, 15) })
    }

    func testWarrantyCard() {
        let f = extract("Warranty card. Model WM-7. Date of purchase: 10/01/2025. This product carries a 2 year warranty from the date of purchase.")
        assertHas(f, .warranty, day(2027, 1, 10))
        let g = extract("Extended warranty valid till March 15, 2027")
        XCTAssertTrue(g.contains { ($0.0 == .warranty || $0.0 == .validUntil) && $0.1 == day(2027, 3, 15) }, "\(g)")
    }

    func testBillDue() {
        let f = extract("Electricity bill. Bill date: 02/06/2025. Amount payable ₹1,840. Due date: 20/06/2025. Pay by this date to avoid late fee.")
        assertHas(f, .due, day(2025, 6, 20))
        XCTAssertEqual(f.count, 1)
        // US order on a US Mac; unambiguous days decide on their own.
        assertHas(extract("Payment due 06/20/2025", dayFirst: false), .due, day(2025, 6, 20))
        assertHas(extract("Payment due 06/20/2025", dayFirst: true), .due, day(2025, 6, 20))
        assertHas(extract("Card valid thru 08/2029"), .validUntil, day(2029, 8, 31))
        // On a US Mac, an Indian document is still read day first.
        assertHas(extract("Electricity bill. Due date: 05/01/2027. Amount payable Rs 1,840.", dayFirst: false), .due, day(2027, 1, 5))
        assertHas(extract("REPUBLIC OF INDIA. Date of Issue 12/03/2018. Date of Expiry 11/03/2027.", dayFirst: false), .expiry, day(2027, 3, 11))
        assertHas(extract("Issued 25/03/2020. Expires 04/05/2030.", dayFirst: false), .expiry, day(2030, 5, 4))
        assertHas(extract("Issued 03/25/2020. Expires 04/05/2030.", dayFirst: true), .expiry, day(2030, 4, 5))
    }

    func testStoreUpcomingKeepsDismissalsAndNotices() throws {
        let index = try FileIndex.inMemory()
        try index.upsert(IndexedFile(path: "/d/passport.pdf", root: "/d", size: 1, modified: Date(), sha256: "a", kind: .document))
        try index.upsert(IndexedFile(path: "/d/bill.pdf", root: "/d", size: 1, modified: Date(), sha256: "b", kind: .document))
        try index.db.execute("INSERT INTO doc_text (path, modified, text, analyzed) VALUES ('/d/passport.pdf', 0, 'Date of Expiry 11/03/2028', 1)")
        try index.db.execute("INSERT INTO doc_text (path, modified, text, analyzed) VALUES ('/d/bill.pdf', 0, 'Due date 20/06/2025', 1)")
        let store = ImportantDateStore(index: index)
        XCTAssertEqual(try store.pendingCount(), 2)
        try store.step(limit: 10, dayFirst: true, calendar: cal)
        XCTAssertEqual(try store.pendingCount(), 0)
        let now = day(2028, 2, 20)
        var up = try store.upcoming(now: now)
        XCTAssertEqual(up.map(\.name), ["passport.pdf"])
        XCTAssertEqual(up[0].daysLeft(now: now, calendar: cal), 20)

        // 30-day notice now, the 7-day one later, each once.
        var due = ImportantDateNotices.due(up, now: now, calendar: cal)
        XCTAssertEqual(due.map(\.flags), [1])
        try store.markNotified(up[0], 1)
        up = try store.upcoming(now: now)
        XCTAssertTrue(ImportantDateNotices.due(up, now: now, calendar: cal).isEmpty)
        due = ImportantDateNotices.due(up, now: day(2028, 3, 6), calendar: cal)
        XCTAssertEqual(due.map(\.flags), [3])

        // The text is read again: the date and what was done with it stay.
        try store.setDismissed(up[0])
        try index.db.execute("UPDATE doc_text SET analyzed=2, text='Passport. Date of Expiry 11/03/2028' WHERE path='/d/passport.pdf'")
        try store.step(limit: 10, dayFirst: true, calendar: cal)
        XCTAssertTrue(try store.upcoming(now: now).isEmpty, "still dismissed")
        XCTAssertEqual(try store.all(for: "/d/passport.pdf").first?.notified, 1)

        // Moving the file keeps its dates.
        try index.movePathRows(from: "/d/passport.pdf", to: "/d/IDs/passport.pdf")
        XCTAssertEqual(try store.all(for: "/d/IDs/passport.pdf").count, 1)
    }
}
