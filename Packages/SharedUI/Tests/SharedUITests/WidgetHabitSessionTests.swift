import Foundation
import Testing
import VaultKit

@testable import SharedUI

private let prague = TimeZone(identifier: "Europe/Prague") ?? .gmt

/// Today is 11 December 2026 at 09:00, a Friday.
private let morning: Date = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = prague
    return calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9)) ?? .distantPast
}()

private let id = "7d1b0a44-2f6e-4c0b-9a57-3a8e5c1f9b02"

private func note(_ goal: String, _ days: [String] = [], id: String? = nil) -> String {
    "---\n" + (id.map { "id: \($0)\n" } ?? "") + "habit: \(goal)\n---\nText.\n\n## !record\n"
        + days.map { "- \($0)\n" }.joined()
}

/// A vault of habits, its session, the snapshot writer and the intake of the checks.
@MainActor
private struct Setup {
    let vault: TempFolder
    let group: TempFolder
    let session: VaultSession
    let mailbox: TaskCheckMailbox
    let intake: TaskCheckIntake
    let writer: WidgetSnapshotWriter

    init(_ notes: [String: String]) async throws {
        vault = try TempFolder()
        let group = try TempFolder()
        self.group = group
        for (name, text) in notes { try vault.write(name, text) }
        session = try await makeIndexedSession(vault)
        mailbox = TaskCheckMailbox(directory: group.url.appending(path: TaskCheck.folderName))
        intake = TaskCheckIntake(mailbox: mailbox)
        writer = WidgetSnapshotWriter(
            folder: group.url,
            colors: {
                let palette = WidgetSnapshot.Colors(ThemePalette.fallback)
                return (palette, palette)
            }, now: { morning }, timeZone: { prague }, reload: {})
    }

    var snapshot: WidgetSnapshot? { WidgetSnapshot.read(in: group.url) }

    func check(_ path: String, day: String, note: String? = nil) throws {
        try mailbox.submit(
            TaskCheck(
                vaultID: session.vault.id, path: path, note: note, line: 0, source: "", tapped: morning, day: day))
    }

    func text(_ path: String) throws -> String {
        try String(contentsOf: vault.url.appending(path: path), encoding: .utf8)
    }
}

@MainActor
@Suite struct WidgetHabitSessionTests {
    @Test func theSnapshotHoldsEveryHabitForTheDaysItKnows() async throws {
        let setup = try await Setup([
            "Read.md": note("every day", ["2026-12-11"], id: id), "Run.md": note("3x week"),
            "Plain.md": "no habit",
        ])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        let habits = try #require(setup.snapshot?.habits)
        #expect(habits.map(\.name) == ["Read", "Run"])
        #expect(habits[0].note == id)
        #expect(habits[0].days.count == WidgetSnapshot.daysAhead + 1)
        let read = try #require(habits[0].days["2026-12-11"])
        #expect(read.isChecked)
        #expect(read.mark == .done)
        #expect(habits[0].days["2026-12-12"]?.isChecked == false)
        #expect(habits[1].days["2026-12-11"]?.detail.contains("0 of 3") == true)
    }

    @Test func aHabitOfALockedNoteIsNeverInIt() async throws {
        let setup = try await Setup(["Read.md": note("every day"), "Run.md": note("every day")])
        defer { setup.session.stop() }
        await setup.writer.update(session: setup.session)
        try setup.vault.write("Run.md" + Vault.lockedSuffix, "sealed")
        await setup.writer.update(session: setup.session)
        #expect(setup.snapshot?.habits?.map(\.name) == ["Read"])
    }

    @Test func aCheckWritesTheDayOfTheTapOnce() async throws {
        let setup = try await Setup(["Read.md": note("every day")])
        defer { setup.session.stop() }
        try setup.check("Read.md", day: "2026-12-10")
        try setup.check("Read.md", day: "2026-12-10")
        let result = await setup.intake.drain(into: setup.session)
        #expect(result.written == 1)
        #expect(result.refused.isEmpty)
        #expect(try setup.text("Read.md").components(separatedBy: "- 2026-12-10").count == 2)
        #expect(setup.mailbox.pending().isEmpty)
    }

    @Test func aRenamedHabitIsFoundByItsID() async throws {
        let setup = try await Setup(["New.md": note("every day", id: id)])
        defer { setup.session.stop() }
        try setup.check("Old.md", day: "2026-12-11", note: id)
        #expect(await setup.intake.drain(into: setup.session).written == 1)
        #expect(try setup.text("New.md").contains("- 2026-12-11"))
    }

    @Test func aNoteThatIsNoHabitAnyMoreOrIsLockedIsNotWritten() async throws {
        let setup = try await Setup(["Plain.md": "text\n", "Read.md": note("every day")])
        defer { setup.session.stop() }
        try setup.vault.write("Read.md" + Vault.lockedSuffix, "sealed")
        try setup.check("Plain.md", day: "2026-12-11")
        try setup.check("Read.md", day: "2026-12-11")
        let result = await setup.intake.drain(into: setup.session)
        #expect(result.refused.sorted { "\($0)" < "\($1)" } == [.habitChanged, .habitLocked])
        #expect(try setup.text("Plain.md") == "text\n")
        #expect(!(try setup.text("Read.md").contains("- 2026-12-11")))
        #expect(setup.mailbox.pending().isEmpty)
    }
}
