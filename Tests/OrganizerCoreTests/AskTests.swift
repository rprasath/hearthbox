import XCTest
@testable import OrganizerCore

/// Phase 4: Ask your documents (retrieval and the answer without Apple Intelligence).
final class AskTests: XCTestCase {
    let texts: [String: String] = [
        "passport.pdf": "Republic of India. Passport. Name: Arjun Kumar. Passport No. K1234567. Date of issue 12/03/2018. Date of expiry 11/03/2028. Place of issue Chennai.",
        "policy.pdf": "Star Health insurance policy for Amma. Policy number 998877665544. Annual premium ₹24,500 payable by 15 June 2025. Sum insured ₹5,00,000.",
        "recipe.pdf": "Grandma's lemon rice. Fry mustard seeds, add rice and lemon juice. Serves four.",
    ]

    private func index() throws -> FileIndex {
        let index = try FileIndex.inMemory()
        for (name, _) in texts {
            try index.upsert(IndexedFile(path: "/docs/\(name)", root: "/docs", size: 10, modified: Date(timeIntervalSince1970: 1_700_000_000),
                                         sha256: "x", kind: .document))
        }
        let texts = self.texts
        try DocumentTextScanner(store: DocumentTextStore(index: index)) { url in
            DocumentFullText(text: texts[url.lastPathComponent] ?? "")
        }.step(limit: 10)
        try SearchIndexer(store: SearchStore(index: index)).step(limit: 100)
        return index
    }

    func testRecognisesQuestionsAndWhatTheyWant() {
        XCTAssertTrue(DocumentAsk.isQuestion("When does my passport expire?"))
        XCTAssertTrue(DocumentAsk.isQuestion("how much is the insurance premium"))
        XCTAssertFalse(DocumentAsk.isQuestion("passport"))
        XCTAssertFalse(DocumentAsk.isQuestion("person:Arjun kind:document"))
        XCTAssertEqual(DocumentAsk.parse("When does my passport expire?").want, .date)
        XCTAssertEqual(DocumentAsk.parse("How much is the premium?").want, .amount)
        let q = DocumentAsk.parse("When does Arjun's passport expire in 2028?", people: [FamilyProfile(name: "Arjun Kumar")],
                                  topics: ["Tax", "Medical"])
        XCTAssertEqual(q.people, ["Arjun Kumar"])
        XCTAssertTrue(q.terms.contains("passport"))
        XCTAssertFalse(q.terms.contains("when"))
        XCTAssertFalse(q.terms.contains("arjun"))
        XCTAssertNotNil(q.from)
        XCTAssertEqual(DocumentAsk.parse("Which medical bills do we have", topics: ["Medical"]).topic, "Medical")
    }

    func testRetrievesTheRightPassagesAndMasksIDs() throws {
        let index = try index()
        let (q, passages) = try DocumentAsk.retrieve("When does my passport expire?", index: index, people: [], topics: [])
        XCTAssertEqual(passages.first?.name, "passport.pdf")
        XCTAssertFalse(passages.contains { $0.name == "recipe.pdf" })
        let text = DocumentAsk.plain(passages.first!.text)
        XCTAssertFalse(text.contains("K1234567"), "the passport number is masked")
        XCTAssertTrue(text.contains("••••4567"))
        XCTAssertTrue(passages.first!.text.contains(SearchStore.markOpen + "Passport"), "matched words are marked")

        // The extractive answer picks the date next to "expiry".
        let answer = DocumentAsk.extractiveAnswer(q, passages: passages)
        XCTAssertEqual(answer, "11/03/2028 (passport.pdf)")
    }

    func testAmountsAndFallbackSentence() throws {
        let index = try index()
        let (q, passages) = try DocumentAsk.retrieve("How much is the insurance premium?", index: index, people: [], topics: [])
        XCTAssertEqual(passages.first?.name, "policy.pdf")
        XCTAssertEqual(DocumentAsk.extractiveAnswer(q, passages: passages), "₹24,500 (policy.pdf)")
        XCTAssertFalse(DocumentAsk.plain(passages.first!.text).contains("998877665544"))

        let (q2, p2) = try DocumentAsk.retrieve("what goes in the lemon rice", index: index, people: [], topics: [])
        XCTAssertEqual(p2.first?.name, "recipe.pdf")
        XCTAssertEqual(DocumentAsk.extractiveAnswer(q2, passages: p2), "Grandma's lemon rice (recipe.pdf)")
    }

    func testNothingFound() throws {
        let index = try index()
        let (q, passages) = try DocumentAsk.retrieve("When is the car service due?", index: index, people: [], topics: [])
        XCTAssertTrue(passages.isEmpty)
        XCTAssertNil(DocumentAsk.extractiveAnswer(q, passages: passages))
    }

    func testPassagesSplitAtSentences() {
        let text = String(repeating: "Words in a sentence here. ", count: 60)
        let parts = DocumentAsk.passages(of: text, size: 200)
        XCTAssertGreaterThan(parts.count, 5)
        XCTAssertTrue(parts.dropLast().allSatisfy { $0.text.hasSuffix(".") })
    }
}
