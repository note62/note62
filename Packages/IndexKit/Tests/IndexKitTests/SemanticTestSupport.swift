import Foundation
import GRDB

@testable import IndexKit

/// Whether the tests of the frameworks of the system run (the first use of Vision takes about a minute and what
/// they find depends on the machine): `NOTE62_SYSTEM_TESTS=1`.
let systemTestsEnabled = ProcessInfo.processInfo.environment["NOTE62_SYSTEM_TESTS"] == "1"

/// A deterministic embedder for the tests: words that belong to one topic (by prefix, diacritics and case do not
/// matter) add to the same component, every other word to a component of its own. Text about bicycles is close to
/// other text about bicycles, whatever the words are.
final class FakeEmbedder: TextEmbedder, @unchecked Sendable {
    static let topics: [[String]] = [
        ["kol", "bicykl", "bike", "retez", "brzd", "servis", "oprav", "cyklo"],
        ["zahrad", "rajc", "okurk", "zaliv", "sazet", "zelenin", "jablo"],
        ["faktur", "platb", "ucet", "zaplat", "invoice"],
        ["ukol", "task", "todo"],
    ]

    let modelID: String
    let dimension = 32
    private let lock = NSLock()
    private var calls = 0
    private var texts: [String] = []
    /// Text that makes `embed` throw.
    var failing: String?

    init(modelID: String = "fake.1") {
        self.modelID = modelID
    }

    var callCount: Int { lock.withLock { calls } }
    var embeddedTexts: [String] { lock.withLock { texts } }

    func embed(_ text: String) throws -> [Float] {
        lock.withLock {
            calls += 1
            texts.append(text)
        }
        if let failing, text.contains(failing) { throw EmbeddingError("fake failure") }
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        var vector = [Float](repeating: 0, count: dimension)
        for word in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            if let topic = Self.topics.firstIndex(where: { $0.contains { word.hasPrefix($0) } }) {
                vector[topic] += 1
            } else {
                let hash = word.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 1_000_003 }
                vector[Self.topics.count + hash % (dimension - Self.topics.count)] += 0.3
            }
        }
        guard vector.contains(where: { $0 != 0 }) else { throw EmbeddingError("no words") }
        return VectorMath.normalized(vector)
    }
}

extension VaultIndex {
    func scalar(_ sql: String) async throws -> Int {
        try await read { db in try Int.fetchOne(db, sql: sql) ?? 0 }
    }
}
