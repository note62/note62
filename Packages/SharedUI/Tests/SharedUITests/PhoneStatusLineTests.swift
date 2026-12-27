import Foundation
import MarkdownKit
import Synchronization
import Testing

@testable import SharedUI

/// The status line under the bar of the iPhone (#1379). The package has no string catalog, so the texts are the English
/// keys; the plural forms of both languages are in ``PluralCatalogTests``.
@Suite struct PhoneStatusLineTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Prague") ?? .gmt
        return calendar
    }()
    private static let czech = Locale(identifier: "cs_CZ")

    private static func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? .now
    }

    private func texts(_ screen: PhoneStatusLine.Screen, _ sync: PhoneStatusLine.Sync) -> [String] {
        PhoneStatusLine.parts(
            screen, sync: sync, now: Self.date(26, 18, 0), locale: Self.czech, calendar: Self.calendar
        ).map(\.text)
    }

    private let synced = PhoneStatusLine.Sync.synced(date(26, 17, 58))

    @Test func theLineOfEveryScreen() {
        #expect(texts(.list(notes: 199), synced) == ["199 notes", "Synced 17:58"])
        #expect(texts(.tasks(overdue: 2, today: 7), synced) == ["2 overdue", "7 today", "Synced 17:58"])
        #expect(texts(.note(words: 312, save: .saved), synced) == ["312 words", "Saved", "Synced 17:58"])
    }

    @Test func nothingOverdueIsLeftOut() {
        #expect(texts(.tasks(overdue: 0, today: 0), synced) == ["0 today", "Synced 17:58"])
    }

    @Test func overdueTasksHaveTheirTone() {
        let parts = PhoneStatusLine.parts(.tasks(overdue: 1, today: 0), sync: .notSetUp)
        #expect(parts.map(\.tone) == [.overdue, .plain])
    }

    @Test func withoutSynchronizationOnlyTheFirstPart() {
        #expect(texts(.list(notes: 199), .notSetUp) == ["199 notes"])
        #expect(texts(.note(words: 312, save: .saved), .notSetUp) == ["312 words", "Saved"])
    }

    @Test func whatIsNotReadyIsNotSaid() {
        #expect(texts(.list(notes: nil), .notSetUp).isEmpty)
        #expect(texts(.note(words: nil, save: nil), synced) == ["Synced 17:58"])
        #expect(texts(.note(words: nil, save: .saved), .notSetUp) == ["Saved"])
    }

    @Test(arguments: [
        (PhoneStatusLine.Sync.syncing, "Syncing…", PhoneStatusLine.Tone.plain),
        (.paused, "Sync Paused", .plain), (.offline, "Offline", .plain),
        (.needsDecision, "Sync Needs Your Decision", .attention), (.failed, "Sync Error", .attention),
        (.conflicts, "Sync Conflicts", .attention), (.incomplete, "Not Fully Synchronized", .attention),
    ])
    func theStateIsSaidInsteadOfTheTime(sync: PhoneStatusLine.Sync, text: String, tone: PhoneStatusLine.Tone) {
        let parts = PhoneStatusLine.parts(.list(notes: 2), sync: sync)
        #expect(parts.map(\.text) == ["2 notes", text])
        #expect(parts.last?.tone == tone)
    }

    @Test func anUnsavedAndAFailedSaveAreSaid() {
        #expect(texts(.note(words: 1, save: .unsaved), .notSetUp) == ["1 words", "Saving…"])
        #expect(texts(.note(words: 1, save: .saving), .notSetUp) == ["1 words", "Saving…"])
        let failed = PhoneStatusLine.parts(.note(words: 1, save: .failed("disk full")), sync: .notSetUp)
        #expect(failed.last == PhoneStatusLine.Part("Not saved", tone: .saveFailed, isKept: true))
    }

    @Test func theTimeOfAnotherDayIsItsDate() {
        let text = PhoneStatusLine.time(
            of: Self.date(25, 17, 58), now: Self.date(26, 8, 0), locale: Self.czech, calendar: Self.calendar)
        #expect(text.contains("25") && text.contains("12") && !text.contains("17:58"))
    }

    @Test func theSynchronizationGoesFirstWhenTheLineIsShortened() {
        let parts = PhoneStatusLine.parts(.tasks(overdue: 2, today: 7), sync: .failed)
        #expect(
            PhoneStatusLine.shortenings(parts).map { $0.map(\.text) }
                == [["2 overdue", "7 today", "Sync Error"], ["2 overdue", "7 today"], ["2 overdue"]])
    }

    @Test(arguments: [SaveStatus.unsaved, .failed("x")])
    func anUnwrittenNoteSurvivesEveryShortening(status: SaveStatus) {
        let parts = PhoneStatusLine.parts(.note(words: 312, save: status), sync: .failed)
        let shortenings = PhoneStatusLine.shortenings(parts)
        #expect(shortenings.count == 3)
        #expect(shortenings.allSatisfy { $0.contains { $0.isKept } })
        #expect(shortenings.last?.count == 1)
    }

    @Test func theStateOfTheSynchronization() {
        let run = Self.date(26, 17, 58)
        func state(
            enabled: Bool = true, tested: Bool = true, _ indicator: SyncIndicator = .synced,
            decision: Bool = false, lastRun: Date? = run, offline: Bool = false
        ) -> PhoneStatusLine.Sync {
            PhoneStatusLine.Sync(
                isEnabled: enabled, isTested: tested, indicator: indicator, needsDecision: decision,
                lastRun: lastRun, isOffline: offline)
        }
        #expect(state(enabled: false, tested: false, .off) == .notSetUp)
        #expect(state(enabled: false, .off) == .paused)
        #expect(state(.synced) == .synced(run))
        #expect(state(.syncing) == .synced(run))
        #expect(state(.syncing, lastRun: nil) == .syncing)
        #expect(state(.error) == .failed)
        #expect(state(.conflicts) == .conflicts)
        #expect(state(.incomplete) == .incomplete)
        #expect(state(.error, decision: true) == .needsDecision)
        #expect(state(.synced, offline: true) == .offline)
        #expect(state(.error, offline: true) == .offline)
        #expect(state(enabled: false, .off, offline: true) == .paused)
    }

    @Test func onlyAPhoneWithAHomeIndicatorHasTheSpace() {
        #expect(PhoneStatusLine.fits(bottomInset: 34))
        #expect(!PhoneStatusLine.fits(bottomInset: 0))
        // Landscape: the indicator takes too much of the inset.
        #expect(!PhoneStatusLine.fits(bottomInset: 21))
    }
}

@Suite @MainActor struct PhoneWordCountTests {
    @Test func theHiddenStableIDIsNotCounted() {
        let text = "---\nid: 0b9e2a54-2f0e-4c55-9a53-0d7a0a1f5c11\n---\nDva krátké  řádky\ntextu\n"
        #expect(PhoneWordCount.words(in: text) == PhoneWordCount.words(in: NoteIdentity.visibleText(text)))
        #expect(PhoneWordCount.words(in: "Dva krátké  řádky\ntextu\n") == 4)
    }

    @Test func anOpenedNoteIsCountedAtOnce() async {
        let model = PhoneWordCount(pause: .seconds(60))
        await model.update(path: "a.md", text: "one two")
        #expect(model.words == 2)
    }

    @Test func typingCountsNothingUntilItPauses() async {
        let box = CountBox()
        let model = PhoneWordCount(pause: .milliseconds(200)) { box.count($0) }
        await model.update(path: "a.md", text: "")
        // Every keystroke cancels the task of the one before it, as `.task(id:)` does.
        var task: Task<Void, Never>?
        var text = ""
        for _ in 0..<100 {
            task?.cancel()
            text += "word "
            task = Task { [text] in await model.update(path: "a.md", text: text) }
        }
        await task?.value
        #expect(model.words == 100)
        #expect(box.calls == 2)
    }
}

/// Counts the calls of a counting closure that runs off the main thread.
private final class CountBox: Sendable {
    private let total = Mutex(0)

    var calls: Int { total.withLock { $0 } }

    func count(_ text: String) -> Int {
        total.withLock { $0 += 1 }
        return PhoneWordCount.words(in: text)
    }
}
