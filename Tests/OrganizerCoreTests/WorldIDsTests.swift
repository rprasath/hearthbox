import XCTest
@testable import OrganizerCore

final class WorldIDsTests: XCTestCase {
    func testRegionDefaultsAndMenu() {
        XCTAssertEqual(IDLabels.defaults(region: "US"), ["Social Security number", "Driver's license", "Passport", "Health insurance", "Bank account"])
        XCTAssertEqual(IDLabels.defaults(region: "in").first, "PAN")
        XCTAssertEqual(IDLabels.defaults(region: "GB")[0], "National Insurance number")
        XCTAssertEqual(IDLabels.defaults(region: "CA")[0], "Social Insurance number")
        XCTAssertEqual(IDLabels.defaults(region: "AU")[0], "Tax file number")
        XCTAssertEqual(IDLabels.defaults(region: "DE"), ["National ID", "Tax ID", "Passport", "Driver's license", "Insurance policy", "Bank account"])
        XCTAssertEqual(IDLabels.defaults(region: nil), IDLabels.other)
        let menu = IDLabels.all(region: "GB")
        XCTAssertEqual(menu.first, "National Insurance number")
        XCTAssertEqual(menu.count, Set(menu).count)
        for l in ["Aadhaar", "Medicare", "Social Security number", "National ID", "Health card"] { XCTAssertTrue(menu.contains(l), l) }
    }

    func testOldProfilesMigrateToLabelledRows() throws {
        let index = try FileIndex.inMemory()
        // A profile as 1.0.0 stored it: fixed keys.
        let old = #"{"id":1,"name":"Emily Johnson","aliases":["Mom"],"relationship":"Mother","employerOrSchool":"","identifiers":{"bankAccount":"6789","pan":"234F"},"emails":[],"phones":[]}"#
        try index.db.execute("INSERT INTO people (name, profile, created) VALUES (?,?,?)", ["Emily Johnson", old, Date()])
        try index.db.execute("PRAGMA user_version=13")
        try index.migrateToVersion14()
        let raw = try XCTUnwrap(try index.db.query("SELECT profile FROM people").first?.string("profile"))
        XCTAssertFalse(raw.contains("identifiers"))
        let p = try XCTUnwrap(try index.profiles().first)
        XCTAssertEqual(p.ids.map(\.label), ["PAN", "Bank account"])
        XCTAssertEqual(p.ids.map(\.last4), ["234F", "6789"])
        // Old shared records (from another Mac on 1.0.0) still read.
        let shared = try JSONDecoder.iso.decode(FamilyProfile.self, from: Data(old.utf8))
        XCTAssertEqual(shared.ids.count, 2)
        // The new form round-trips.
        let back = try JSONDecoder().decode(FamilyProfile.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }

    func testMatcherUsesLastFourWhateverTheLabel() {
        let emily = FamilyProfile(id: 1, name: "Emily Johnson", ids: [PersonID(label: "My work badge", number: "AB-99-6789")])
        let james = FamilyProfile(id: 2, name: "James Johnson", ids: [PersonID(label: "Social Security number", number: "123-45-4321")])
        let m = PersonMatcher(people: [emily, james])
        // An SSN line ends in James's last 4: the label he gave doesn't matter, the word "SSN" boosts it.
        var s = m.scores(fileName: "w2.pdf", text: "Employee SSN: XXX-XX-4321\nWages 52,000")
        XCTAssertEqual(s.first?.personID, 2)
        XCTAssertEqual(s.first?.score, 4)
        // Emily's custom label: last 4 next to "account" still counts.
        s = m.scores(fileName: "x.pdf", text: "Account number ****6789")
        XCTAssertEqual(s.first?.personID, 1)
        XCTAssertEqual(s.first?.score, 4)
        // A masked number with no ID word is a weaker hint; a bare 4-digit year is nothing.
        s = m.scores(fileName: "x.pdf", text: "Ref xxxxxx6789")
        XCTAssertEqual(s.first?.score, 2)
        XCTAssertTrue(m.scores(fileName: "x.pdf", text: "Report for 4321 and 6789").isEmpty)
    }

    func testNationalIDFormatsAreFoundAndMasked() {
        let text = """
            SSN 123-45-6789. NI number QQ 12 34 56 C. SIN 046-454-286. PAN ABCDE1234F. Aadhaar 2345 6789 0123.
            Passport no. X12345678 and AB1234567. IBAN GB82 WEST 1234 5698 7654 32. Card 4111 1111 1111 1111, ending xxxx xxxx xxxx 5678.
            """
        let ids = EntityExtractor.extract(text).filter { (e: DocumentEntity) -> Bool in e.kind == .id }.map { (e: DocumentEntity) -> String in e.value }
        for last in ["6789", "456C", "4286", "234F", "0123", "5678", "4567", "7654", "1111"] {
            XCTAssertTrue(ids.contains { $0.hasSuffix(last) }, "missing \(last) in \(ids)")
        }
        // Only the last 4 characters are kept.
        XCTAssertTrue(ids.allSatisfy { (v: String) -> Bool in v.replacingOccurrences(of: "•", with: "").count == 4 }, "\(ids)")
        XCTAssertFalse(ids.contains { $0.contains("123-45") })
        XCTAssertTrue(SpotlightPrivacy.isSensitive(topic: "Finance", entities: EntityExtractor.extract("SSN 123-45-6789")))
        XCTAssertTrue(SpotlightPrivacy.isSensitiveTopic("ID & Certificates"))
    }
}
