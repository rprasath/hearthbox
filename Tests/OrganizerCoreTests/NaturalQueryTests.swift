import XCTest
@testable import OrganizerCore

private struct FakeModel: QuestionInterpreting {
    let engineName = "Fake"
    let answer: QuestionReading?
    func read(_ question: String, context: QuestionContext) async throws -> QuestionReading {
        guard let answer else { throw CocoaError(.featureUnsupported) }
        return answer
    }
}

final class NaturalQueryTests: XCTestCase {
    private let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    private var context: QuestionContext {
        QuestionContext(people: ["Arjun Kumar", "Amma"], places: ["Goa", "Bengaluru"], topics: ["Finance", "Medical", "School"],
                        today: utc.date(from: DateComponents(year: 2025, month: 6, day: 1))!)
    }

    func testModelAnswerBecomesFiltersAndUnknownNamesAreDropped() async {
        let model = FakeModel(answer: QuestionReading(keywords: ["beach", "the", "Arjun"], people: ["arjun", "Bob"], place: "goa",
                                                      topic: "Holidays", kind: "photo", from: "2023", to: nil))
        let f = await NaturalQuery.interpret("photos of Arjun at the beach in Goa in 2023", engine: model, context: context, calendar: utc)
        XCTAssertEqual(f.people, ["Arjun Kumar"], "first name matches the family name; Bob is unknown")
        XCTAssertEqual(f.places, ["Goa"])
        XCTAssertEqual(f.topics, [], "topics must be in the list")
        XCTAssertEqual(f.kinds, [.photo])
        XCTAssertEqual(f.words, ["beach"], "stopwords and names already used are dropped")
        XCTAssertEqual(f.from, utc.date(from: DateComponents(year: 2023, month: 1, day: 1)))
        XCTAssertEqual(f.to, utc.date(from: DateComponents(year: 2023, month: 12, day: 31, hour: 23, minute: 59, second: 59)))
        // Shown as chips: the filters survive a round trip through the search field.
        XCTAssertEqual(SearchQuery.parse(f.text, calendar: utc).people, ["Arjun Kumar"])
    }

    func testUnknownPlaceIsSearchedAsAWord() async {
        let model = FakeModel(answer: QuestionReading(place: "Ooty"))
        let f = await NaturalQuery.interpret("pictures from Ooty", engine: model, context: context, calendar: utc)
        XCTAssertEqual(f.words, ["Ooty"])
    }

    func testFallsBackToRulesWhenTheModelFails() async {
        let f = await NaturalQuery.interpret("show me Amma's medical documents from last year", engine: FakeModel(answer: nil),
                                             context: context, calendar: utc)
        XCTAssertEqual(f.kinds, [.document])
        XCTAssertEqual(f.topics, ["Medical"])
        XCTAssertEqual(f.from, utc.date(from: DateComponents(year: 2024, month: 1, day: 1)))
        XCTAssertTrue(f.words.allSatisfy { !NaturalQuery.stopwords.contains($0) }, "\(f.words)")
    }

    func testRulesWithoutAnyModel() async {
        let f = await NaturalQuery.interpret("photos of Arjun with the dog in Goa 2022", engine: nil, context: context, calendar: utc)
        XCTAssertEqual(f.people, ["Arjun Kumar"])
        XCTAssertEqual(f.places, ["Goa"])
        XCTAssertEqual(f.kinds, [.photo])
        XCTAssertEqual(f.words, ["dog"])
        XCTAssertEqual(f.from, utc.date(from: DateComponents(year: 2022, month: 1, day: 1)))
    }

    func testModelExtrasNotInTheQuestionAreDropped() async {
        // A small model may add another family member, a topic and today's date.
        let model = FakeModel(answer: QuestionReading(keywords: ["dog", "sunset"], people: ["Arjun Kumar", "Amma"], place: "Goa",
                                                      topic: "School", kind: "photo", from: "2025-06-01", to: "2025-06-01"))
        let f = await NaturalQuery.interpret("pictures of Arjun with our dog in Goa last summer", engine: model, context: context, calendar: utc)
        XCTAssertEqual(f.people, ["Arjun Kumar"])
        XCTAssertEqual(f.topics, [])
        XCTAssertEqual(f.words, ["dog"])
        XCTAssertEqual(f.kinds, [.photo])
        XCTAssertEqual(f.from, utc.date(from: DateComponents(year: 2024, month: 4, day: 1)), "last summer, from the rules")
        XCTAssertEqual(f.to, utc.date(from: DateComponents(year: 2024, month: 8, day: 31, hour: 23, minute: 59, second: 59)))
    }

    func testMonthNames() async {
        let f = await NaturalQuery.interpret("documents from March 2023", engine: nil, context: context, calendar: utc)
        XCTAssertEqual(f.from, utc.date(from: DateComponents(year: 2023, month: 3, day: 1)))
        XCTAssertEqual(f.to, utc.date(from: DateComponents(year: 2023, month: 3, day: 31, hour: 23, minute: 59, second: 59)))
        XCTAssertEqual(f.kinds, [.document])
        XCTAssertEqual(f.words, [])
    }

    func testLooksLikeQuestion() {
        XCTAssertTrue(NaturalQuery.looksLikeQuestion("photos of Arjun at the beach"))
        XCTAssertTrue(NaturalQuery.looksLikeQuestion("where is my passport?"))
        XCTAssertFalse(NaturalQuery.looksLikeQuestion("hdfc"))
        XCTAssertFalse(NaturalQuery.looksLikeQuestion("arjun dog"))
        XCTAssertFalse(NaturalQuery.looksLikeQuestion("person:Arjun kind:photos beach 2023"))
    }
}
