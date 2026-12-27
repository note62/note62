import Foundation
import Testing

@testable import SyncKit

/// The same note created on two devices before they synchronize, typically the daily note (docs/06, "A note created
/// on two devices").
@Suite(.timeLimit(.minutes(3))) struct NewNoteSyncTests {
    private static let path = "Daily/2026-12-27.md"

    /// The daily note as a device creates it: the template under its own stable ID.
    private static func created(_ id: String, adding text: String = "") -> String {
        "---\nid: \(id)\n---\n# 2026-12-27\n\n\(text)"
    }

    /// What the app hands over, for notes written as `created(_:adding:)` writes them.
    private static func rules(linked: Set<String> = []) -> NewNoteRules {
        let withoutID: @Sendable (String) -> String = { text in
            text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.hasPrefix("id: ") ? "id:" : String($0) }.joined(separator: "\n")
        }
        return NewNoteRules(
            id: { text in
                text.split(separator: "\n").first { $0.hasPrefix("id: ") }.map { String($0.dropFirst(4)) }
            },
            withoutID: withoutID,
            isUntouched: { _, text in withoutID(text) == withoutID(created("x")) },
            isLinked: { _, id in linked.contains(id) })
    }

    private struct Outcome {
        var first: TestDevice
        var second: TestDevice
        var report: SyncReport
    }

    /// Both devices create the note, then `first` synchronizes before `second`, and `first` once more.
    private func synchronize(
        first: String, second: String, rules: NewNoteRules? = rules()
    ) async throws -> Outcome {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let one = TestDevice("One", server: server, clock: clock, newNotes: rules)
        let two = TestDevice("Two", server: server, clock: clock, newNotes: rules)
        await one.edit(Self.path, first)
        await two.edit(Self.path, second)
        try await one.sync()
        let report = try await two.sync()
        try await one.sync()
        return Outcome(first: one, second: two, report: report)
    }

    private func expect(_ text: String, on outcome: Outcome) async throws {
        #expect(outcome.report.conflicts.isEmpty)
        #expect(await outcome.first.local.text(Self.path) == text)
        #expect(await outcome.second.local.text(Self.path) == text)
        // A second run changes nothing.
        for device in [outcome.first, outcome.second] {
            let again = try await device.sync()
            #expect(again.uploaded.isEmpty && again.downloaded.isEmpty && again.merged.isEmpty)
            #expect(again.conflicts.isEmpty)
            #expect(await device.local.text(Self.path) == text)
        }
    }

    @Test(arguments: [("aaa", "bbb"), ("bbb", "aaa")])
    func notesThatDifferOnlyInTheIDAreJoinedUnderTheOneOnTheServer(first: String, second: String) async throws {
        let outcome = try await synchronize(first: Self.created(first), second: Self.created(second))
        try await expect(Self.created(first), on: outcome)
        let replaced = await outcome.second.history.records
        #expect(replaced.map(\.data) == [Data(Self.created(second).utf8)])
        #expect(replaced.map(\.reason) == [.replacedByMerge])
    }

    @Test(arguments: [true, false])
    func theVersionWithTheContentOfTheUserWinsOverTheUntouchedOne(writtenFirst: Bool) async throws {
        let written = Self.created("mine", adding: "Bought milk.\n")
        let untouched = Self.created("empty")
        let outcome = try await synchronize(
            first: writtenFirst ? written : untouched, second: writtenFirst ? untouched : written)
        try await expect(written, on: outcome)
        // The untouched version went to the history of the device that found the two.
        let kept = await outcome.second.history.records.map(\.data)
        #expect(kept == [Data(untouched.utf8)])
    }

    @Test(arguments: [true, false])
    func twoVersionsWithTheirOwnTextAreAConflict(swapped: Bool) async throws {
        let texts = [Self.created("aaa", adding: "one\n"), Self.created("bbb", adding: "two\n")]
        let outcome = try await synchronize(first: texts[swapped ? 1 : 0], second: texts[swapped ? 0 : 1])
        #expect(outcome.report.conflicts.map(\.path) == [Self.path])
    }

    /// The ID of the second device would disappear, and a link uses it.
    @Test(arguments: ["", "Bought milk.\n"])
    func aLinkedIDThatWouldDisappearIsAConflict(addedByTheFirst: String) async throws {
        let outcome = try await synchronize(
            first: Self.created("aaa", adding: addedByTheFirst), second: Self.created("bbb"),
            rules: Self.rules(linked: ["bbb"]))
        #expect(outcome.report.conflicts.map(\.path) == [Self.path])
    }

    /// The ID on the server would disappear under the content of the second device, and a link uses it.
    @Test func aLinkedIDOnTheServerIsNotReplaced() async throws {
        let outcome = try await synchronize(
            first: Self.created("aaa"), second: Self.created("bbb", adding: "Bought milk.\n"),
            rules: Self.rules(linked: ["aaa"]))
        #expect(outcome.report.conflicts.map(\.path) == [Self.path])
    }

    /// Equal for Swift, other bytes: the two are not the same note.
    @Test func anotherNormalizationOfTheSameLettersIsAConflict() async throws {
        let outcome = try await synchronize(
            first: Self.created("aaa", adding: "\u{E9}\n"), second: Self.created("bbb", adding: "e\u{301}\n"))
        #expect(outcome.report.conflicts.map(\.path) == [Self.path])
    }

    @Test func withoutTheRulesOfTheAppItStaysAConflict() async throws {
        let outcome = try await synchronize(first: Self.created("aaa"), second: Self.created("bbb"), rules: nil)
        #expect(outcome.report.conflicts.map(\.path) == [Self.path])
    }
}
