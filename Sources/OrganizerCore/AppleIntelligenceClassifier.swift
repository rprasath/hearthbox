import Foundation

#if canImport(FoundationModels) && compiler(>=6.2) && !NO_APPLE_INTELLIGENCE
import FoundationModels

@available(macOS 26.0, *)
@Generable
struct GeneratedTopic {
    @Guide(description: "The single best folder for this document, copied exactly from the list of allowed topics.")
    var topic: String
    @Guide(description: "A short plain sentence (max 12 words) saying what the document is, e.g. 'Bank statement for March 2024'.")
    var summary: String
    @Guide(description: "How sure you are, from 0 (guessing) to 100 (certain).")
    var confidence: Int
    @Guide(description: "A clear file name for this document without extension, max 8 words, starting with its date as yyyy-MM when known, e.g. '2024-03 HDFC Bank Statement' or 'Apollo Hospital Blood Test Report'. No slashes or colons.")
    var suggestedName: String
    @Guide(description: "Who the document is about: exactly one name from the list of family members, or 'Shared/Unknown' if it is about the whole family, someone else, or you cannot tell.")
    var person: String
}

/// Uses Apple's on-device language model (Apple Intelligence). Private, free and offline.
@available(macOS 26.0, *)
public struct AppleIntelligenceClassifier: TopicClassifier {
    public let engineName = "Apple Intelligence"
    public init() {}

    public static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    public func suggest(fileName: String, text: String, topics: [String]) async throws -> TopicSuggestion {
        try await suggest(fileName: fileName, text: text, topics: topics, people: [])
    }

    public func suggest(fileName: String, text: String, topics: [String], people: [FamilyProfile]) async throws -> TopicSuggestion {
        let session = LanguageModelSession(instructions: """
            You sort personal documents into folders. Pick exactly one topic from the allowed list. \
            If none fits, answer "\(Topics.needsYourCall)". Never invent new topics.
            """)
        // Only names, nicknames, relationship, birth year and employer: never ID numbers or contacts.
        let family = people.isEmpty ? "(none: answer \(People.sharedOrUnknown))"
            : people.map { "- " + $0.aiSummary }.joined(separator: "\n")
        let prompt = """
            Allowed topics: \(topics.joined(separator: ", ")), \(Topics.needsYourCall)
            Family members:
            \(family)
            File name: \(fileName)
            Start of the document:
            \(text.isEmpty ? "(no readable text)" : text)
            """
        let answer = try await session.respond(to: prompt, generating: GeneratedTopic.self).content
        let topic = Topics.match(answer.topic, in: topics) ?? Topics.needsYourCall
        let conf = topic == Topics.needsYourCall ? 0 : Double(max(0, min(100, answer.confidence))) / 100
        let name = answer.suggestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let person = people.first { $0.name.caseInsensitiveCompare(answer.person.trimmingCharacters(in: .whitespaces)) == .orderedSame }
        return TopicSuggestion(topic: topic, summary: answer.summary, confidence: conf, engine: engineName,
                               suggestedName: name.isEmpty ? nil : name, person: person?.name)
    }
}
#endif

public enum Classifiers {
    /// Apple's on-device model when this Mac supports it, otherwise the keyword engine.
    public static func best(learned: [String: String]) -> any TopicClassifier {
        #if canImport(FoundationModels) && compiler(>=6.2) && !NO_APPLE_INTELLIGENCE
        if #available(macOS 26.0, *), AppleIntelligenceClassifier.isAvailable {
            return LearnedFirst(learned: KeywordClassifier(learned: learned), main: AppleIntelligenceClassifier())
        }
        #endif
        return KeywordClassifier(learned: learned)
    }
}

/// Applies the user's own corrections first, then asks the main engine.
struct LearnedFirst: TopicClassifier {
    let learned: KeywordClassifier
    let main: any TopicClassifier
    var engineName: String { main.engineName }

    func suggest(fileName: String, text: String, topics: [String]) async throws -> TopicSuggestion {
        try await suggest(fileName: fileName, text: text, topics: topics, people: [])
    }

    func suggest(fileName: String, text: String, topics: [String], people: [FamilyProfile]) async throws -> TopicSuggestion {
        let name = fileName.lowercased()
        if let (_, topic) = learned.learned.first(where: { name.contains($0.key) && topics.contains($0.value) }) {
            return TopicSuggestion(topic: topic, summary: KeywordClassifier.summary(text, fileName: fileName),
                                   confidence: 0.9, engine: "Your earlier choice")
        }
        do {
            return try await main.suggest(fileName: fileName, text: text, topics: topics, people: people)
        } catch {
            // e.g. the model refused or the context was too long: fall back to keywords.
            return try await learned.suggest(fileName: fileName, text: text, topics: topics)
        }
    }
}
