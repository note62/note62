import Foundation
import Testing
import VaultKit

@testable import SharedUI

private let prague = TimeZone(identifier: "Europe/Prague") ?? .gmt

/// Today is 11 December 2026 at 09:00.
private let morning: Date = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = prague
    return calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9)) ?? .distantPast
}()

private let tasks = """
    - [ ] late @2026-12-01
    - [ ] today !! @2026-12-11 23:00
    - [@] going @2026-12-11
    - [x] done @2026-12-11
    - [-] cancelled @2026-12-11
    - [~] deferred @2026-12-11
    - [ ] no date
    - [ ] tomorrow @2026-12-12
    - [ ] far away @2027-02-01
    """

@MainActor
@Suite struct WidgetSnapshotWriterTests {
    @MainActor
    private final class Setup {
        let vault: TempFolder
        let group: TempFolder
        var reloads = 0
        var session: VaultSession

        init(_ notes: [String: String]) async throws {
            vault = try TempFolder()
            group = try TempFolder()
            for (name, text) in notes { try vault.write(name, text) }
            session = try await makeIndexedSession(vault)
        }

        lazy var writer = WidgetSnapshotWriter(
            folder: group.url,
            colors: {
                let palette = WidgetSnapshot.Colors(ThemePalette.fallback)
                return (palette, palette)
            }, now: { morning }, timeZone: { prague }, reload: { [unowned self] in reloads += 1 })

        var snapshot: WidgetSnapshot? { WidgetSnapshot.read(in: group.url) }
    }

    @Test func theSnapshotHoldsWhatIsDueAndTheNextDays() async throws {
        let id = "0b6f1c2e-5d0a-4a57-9a1b-3f4d1e2c7a90"
        let setup = try await Setup(["A.md": "---\nid: \(id)\n---\n" + tasks, "B.md": "- [ ] bare @2026-12-11"])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        let snapshot = try #require(setup.snapshot)
        #expect(snapshot.items.map(\.text).sorted() == ["bare", "going", "late", "today", "tomorrow"])
        #expect(snapshot.earlier == 1)
        #expect(snapshot.days == ["2026-12-11": 3, "2026-12-12": 1])
        #expect(snapshot.written == "2026-12-11")
        #expect(snapshot.through == "2026-12-18")
        let today = try #require(snapshot.items.first { $0.text == "today" })
        #expect(today.time == "23:00")
        #expect(today.priority == "!!")
        #expect(today.link == NoteLink(vaultID: setup.session.vault.id, noteID: id)?.urlString)
        let bare = try #require(snapshot.items.first { $0.text == "bare" })
        #expect(bare.link == nil)
        #expect(snapshot.light.background.hasPrefix("#"))
        #expect(setup.reloads == 1)
        // Nothing changed: the widgets are not drawn again.
        await setup.writer.update(session: setup.session)
        #expect(setup.reloads == 1)
    }

    @Test func aLockedNoteIsNeverInIt() async throws {
        let setup = try await Setup([
            "A.md": "- [ ] open @2026-12-11", "Secret.md.n62lock": "- [ ] hidden @2026-12-11",
        ])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        #expect(setup.snapshot?.items.map(\.text) == ["open"])
        #expect(setup.snapshot?.days == ["2026-12-11": 1])
    }

    @Test func aNoteThatIsBeingLockedLeavesAtOnce() async throws {
        let setup = try await Setup(["A.md": "- [ ] open @2026-12-11", "B.md": "- [ ] private @2026-12-11"])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        for observer in setup.session.observers.protection.values { observer(["B.md"]) }
        #expect(setup.snapshot?.items.map(\.text) == ["open"])
        #expect(setup.snapshot?.days == ["2026-12-11": 1])
        #expect(setup.reloads == 2)
    }

    @Test func aLockedNoteLeavesAlsoWithTheTasksThatAreNotListed() async throws {
        let many = String(repeating: "- [ ] private @2026-12-11\n", count: WidgetSnapshot.itemLimit + 5)
        let setup = try await Setup(["A.md": "- [ ] open @2026-12-20", "B.md": many])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        for observer in setup.session.observers.protection.values { observer(["B.md"]) }
        #expect(setup.snapshot?.items.isEmpty == true)
        #expect(setup.snapshot?.days == ["2026-12-11": 0])
    }

    @Test func aClearedSnapshotStaysClearedByTheUpdatesAskedBefore() async throws {
        let setup = try await Setup(["A.md": "- [ ] open @2026-12-11"])
        defer { setup.session.stop() }
        let writer = setup.writer
        let first = Task { @MainActor in await writer.update(session: setup.session) }
        let second = Task { @MainActor in await writer.update(session: setup.session) }
        let cleared = Task { @MainActor in await writer.update(session: nil) }
        await first.value
        await second.value
        await cleared.value
        #expect(setup.snapshot == nil)
    }

    @Test func anotherWindowOfTheVaultDoesNotStopTheWatchOnLocking() async throws {
        let setup = try await Setup(["A.md": "- [ ] open @2026-12-11", "B.md": "- [ ] private @2026-12-11"])
        let second = try await makeIndexedSession(setup.vault)
        defer {
            setup.session.stop()
            second.stop()
        }
        await setup.writer.update(session: setup.session)
        await setup.writer.updateInBackground(session: second)
        for observer in setup.session.observers.protection.values { observer(["B.md"]) }
        #expect(setup.snapshot?.items.map(\.text) == ["open"])
    }

    @Test func aVaultRemovedBeforeItsFirstWriteIsNotWritten() async throws {
        let setup = try await Setup(["A.md": "- [ ] open @2026-12-11"])
        defer { setup.session.stop() }
        let writer = setup.writer
        let first = Task { @MainActor in await writer.update(session: setup.session) }
        let removal = Task { @MainActor in writer.remove(vaultIDs: [setup.session.vault.id]) }
        await first.value
        await removal.value
        #expect(setup.snapshot == nil)
    }

    @Test func aNoteRenamedAndLockedBeforeTheNextWriteLeaves() async throws {
        let id = "7d1a7f0e-9b7a-4b8e-8a8c-1f2e3d4c5b6a"
        let setup = try await Setup([
            "A.md": "- [ ] open @2026-12-11", "B.md": "---\nid: \(id)\n---\n- [ ] private @2026-12-11",
            "C.md": "- [ ] bare @2026-12-11",
        ])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        // Renamed by another program: only the stable ID still says which note it is.
        try FileManager.default.moveItem(
            at: setup.vault.url.appending(path: "B.md"), to: setup.vault.url.appending(path: "Renamed.md"))
        for observer in setup.session.observers.protection.values { observer(["Renamed.md"]) }
        #expect(setup.snapshot?.items.map(\.text).sorted() == ["bare", "open"])
        // Renamed in the app, a note without an ID: the path follows.
        for observer in setup.session.observers.moves.values { observer([(from: "C.md", to: "D.md")]) }
        #expect(setup.snapshot?.items.map(\.path).sorted() == ["A.md", "D.md"])
        for observer in setup.session.observers.protection.values { observer(["D.md"]) }
        #expect(setup.snapshot?.items.map(\.text) == ["open"])
    }

    @Test func aRenameInTheAppLeavesTheTasksInTheWidget() async throws {
        let setup = try await Setup(["Folder/A.md": "- [ ] open @2026-12-11"])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        let rename = try #require(setup.session.renameModel(for: "Folder"))
        rename.name = "New"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        for _ in 0..<100 where setup.snapshot?.items.map(\.path) != ["New/A.md"] {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(setup.snapshot?.items.map(\.path) == ["New/A.md"])
        #expect(setup.snapshot?.days == ["2026-12-11": 1])
    }

    @Test func theFirstWriteOfTheVaultBeforeDoesNotComeAfterTheSwitch() async throws {
        let setup = try await Setup(["A.md": "- [ ] first @2026-12-11"])
        let other = try await Setup(["A.md": "- [ ] second @2026-12-11"])
        defer { setup.session.stop() }
        // The other vault cannot be read yet: nothing replaces what would be written for the first one.
        other.session.stop()
        let writer = setup.writer
        let first = Task { @MainActor in await writer.update(session: setup.session) }
        let second = Task { @MainActor in await writer.update(session: other.session) }
        await first.value
        await second.value
        #expect(setup.snapshot == nil)
    }

    @Test func ofTwoWindowsTheOneThatReportedLastCounts() async throws {
        let setup = try await Setup(["A.md": "- [ ] first @2026-12-11"])
        let other = try await Setup(["A.md": "- [ ] second @2026-12-11"])
        defer {
            setup.session.stop()
            other.session.stop()
        }
        await setup.writer.update(session: setup.session)
        await setup.writer.update(session: other.session)
        // A rename, a change in the background and an earlier window of the first vault write nothing over it.
        for observer in setup.session.observers.moves.values { observer([(from: "A.md", to: "B.md")]) }
        await setup.writer.updateInBackground(session: setup.session)
        try await Task.sleep(for: .milliseconds(200))
        #expect(setup.snapshot?.items.map(\.text) == ["second"])
        await setup.writer.update(session: nil)
        for observer in setup.session.observers.moves.values { observer([(from: "B.md", to: "A.md")]) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(setup.snapshot == nil)
        await setup.writer.update(session: setup.session)
        #expect(setup.snapshot?.items.map(\.text) == ["first"])
    }

    @Test func aLaunchInTheBackgroundKeepsTheVaultOfTheFileUpToDate() async throws {
        let setup = try await Setup(["A.md": "- [ ] open @2026-12-11"])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        let launched = WidgetSnapshotWriter(
            folder: setup.group.url,
            colors: {
                let palette = WidgetSnapshot.Colors(ThemePalette.fallback)
                return (palette, palette)
            }, now: { morning.addingTimeInterval(24 * 3600) }, timeZone: { prague }, reload: {})
        await launched.updateInBackground(session: setup.session)
        #expect(setup.snapshot?.written == "2026-12-12")
    }

    @Test func aLockInAnotherVaultDoesNotDropThePendingWrite() async throws {
        let setup = try await Setup(["A.md": "- [ ] first @2026-12-11"])
        let other = try await Setup(["A.md": "- [ ] second @2026-12-11"])
        defer {
            setup.session.stop()
            other.session.stop()
        }
        await setup.writer.update(session: setup.session)
        let writer = setup.writer
        let pending = Task { @MainActor in await writer.update(session: other.session) }
        // The earlier window locks and renames a note while the write of the shown vault is on its way.
        let elsewhere = Task { @MainActor in
            for observer in setup.session.observers.protection.values { observer(["A.md"]) }
            for observer in setup.session.observers.moves.values { observer([(from: "A.md", to: "B.md")]) }
        }
        await pending.value
        await elsewhere.value
        #expect(setup.snapshot?.items.map(\.text) == ["second"])
    }

    @Test(arguments: ["", "\u{FEFF}"]) func aNoteReplacedByALockedOneGivesNothing(mark: String) async throws {
        let setup = try await Setup(["A.md": "- [ ] open @2026-12-11", "B.md": "- [ ] private @2026-12-11"])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        // Another program or the sync writes the locked form over the note; the index has the old text.
        setup.session.stop()
        let session = try await makeIndexedSession(setup.vault)
        defer { session.stop() }
        try setup.vault.write("B.md", mark + "N62LOCK 1\nciphertext\n- [ ] private @2026-12-11")
        await setup.writer.update(session: session)
        #expect(setup.snapshot?.items.map(\.text) == ["open"])
        #expect(setup.snapshot?.days == ["2026-12-11": 1])
    }

    @Test func theFileThatIsGoneIsNotShownWhileTheIndexLagsBehind() async throws {
        let setup = try await Setup(["A.md": "- [ ] open @2026-12-11", "B.md": "- [ ] private @2026-12-11"])
        defer { setup.session.stop() }
        setup.session.stop()
        let session = try await makeIndexedSession(setup.vault)
        defer { session.stop() }
        try FileManager.default.moveItem(
            at: setup.vault.url.appending(path: "B.md"), to: setup.vault.url.appending(path: "B.md.n62lock"))
        await setup.writer.update(session: session)
        #expect(setup.snapshot?.items.map(\.text) == ["open"])
    }

    @Test func anotherVaultNoVaultAndARemovedVaultTakeItAway() async throws {
        let setup = try await Setup(["A.md": "- [ ] first @2026-12-11"])
        let other = try await Setup(["A.md": "- [ ] second @2026-12-11"])
        defer {
            setup.session.stop()
            other.session.stop()
        }
        await setup.writer.update(session: setup.session)
        // In the background only the vault it shows counts.
        await setup.writer.updateInBackground(session: other.session)
        #expect(setup.snapshot?.items.map(\.text) == ["first"])
        await setup.writer.update(session: other.session)
        #expect(setup.snapshot?.items.map(\.text) == ["second"])
        setup.writer.remove(vaultIDs: [setup.session.vault.id])
        #expect(setup.snapshot != nil)
        setup.writer.remove(vaultIDs: [other.session.vault.id])
        #expect(setup.snapshot == nil)
        await setup.writer.update(session: setup.session)
        await setup.writer.update(session: nil)
        #expect(setup.snapshot == nil)
    }

    @Test func withoutAnAppGroupNothingHappens() async throws {
        let setup = try await Setup(["A.md": "- [ ] open @2026-12-11"])
        defer { setup.session.stop() }
        var reloads = 0
        let writer = WidgetSnapshotWriter(
            folder: nil,
            colors: {
                let palette = WidgetSnapshot.Colors(ThemePalette.fallback)
                return (palette, palette)
            }, reload: { reloads += 1 })
        await writer.update(session: setup.session)
        await writer.update(session: nil)
        #expect(reloads == 0)
    }

    @Test(.timeLimit(.minutes(2))) func aLargeVaultIsWrittenQuickly() async throws {
        var notes: [String: String] = [:]
        for note in 0..<1500 {
            let day = 1 + note % 28
            notes["Folder\(note % 20)/Note \(note).md"] =
                "# Note \(note)\n\n" + String(repeating: "Some ordinary text of a note.\n", count: 20)
                + "- [ ] a \(note) @2026-12-\(String(format: "%02d", day))\n- [ ] b \(note)\n- [x] c @2026-12-01\n"
        }
        let setup = try await Setup(notes)
        defer { setup.session.stop() }
        let started = ContinuousClock.now
        await setup.writer.update(session: setup.session)
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(setup.snapshot?.items.count == WidgetSnapshot.itemLimit)
        let size = try Data(contentsOf: setup.group.url.appending(path: WidgetSnapshot.fileName)).count
        #expect(size < 100_000)
    }
}
