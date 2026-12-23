import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// "Open Notes In" applies to a note opened from a list, also to the one the session already has open (#1202).
@MainActor
@Suite struct ListOpeningTests {
    private func opened(_ folder: TempFolder, _ path: String) async throws -> VaultSession {
        let session = try await makeIndexedSession(folder)
        session.open(path)
        #expect(await eventually { session.openNote?.path == path })
        return session
    }

    private func vault() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        return folder
    }

    /// What the window does: the mode follows the count of opened notes (`DefaultViewModeApplier`).
    private func mode(
        after action: () -> Void, in session: VaultSession, rule: inout OpenedNoteModeRule, current: ViewMode,
        choice: DefaultViewMode = .preview
    ) -> ViewMode {
        let before = session.noteOpenCount
        action()
        guard session.noteOpenCount != before else { return current }
        return rule.mode(
            current: current, choice: choice, session: ObjectIdentifier(session),
            editorRequests: session.editorRequestCount)
    }

    @Test func tappingTheNoteLeftOpenInTheSessionAppliesTheDefaultMode() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        var rule = OpenedNoteModeRule()
        let shown = mode(
            after: { session.openFromList("A.md", besideList: false) { session.select("A.md") } },
            in: session, rule: &rule, current: .editor)
        #expect(shown == .preview)
    }

    @Test func tappingTheNoteShownBesideTheListKeepsTheMode() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        var rule = OpenedNoteModeRule()
        let shown = mode(
            after: { session.openFromList("A.md", besideList: true) { session.select("A.md") } },
            in: session, rule: &rule, current: .editor)
        #expect(shown == .editor)
    }

    @Test func anotherNoteCountsOnce() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        let before = session.noteOpenCount
        session.openFromList("B.md", besideList: false) { session.select("B.md") }
        #expect(session.noteOpenCount == before + 1)
    }

    @Test func aViewOverTheNoteMakesItNotShown() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        session.openFixedView(.taskBoard)
        let before = session.noteOpenCount
        session.openFromList("A.md", besideList: true) { session.open("A.md") }
        #expect(session.noteOpenCount == before + 1)
    }

    @Test func aRowThatOpensNoNoteCountsNothing() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        let before = session.noteOpenCount
        session.openFromList("Missing.png", besideList: false) {}
        #expect(session.noteOpenCount == before)
    }

    @Test func lastUsedKeepsTheMode() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        var rule = OpenedNoteModeRule()
        let shown = mode(
            after: { session.openFromList("A.md", besideList: false) { session.select("A.md") } },
            in: session, rule: &rule, current: .preview, choice: .lastUsed)
        #expect(shown == .preview)
    }

    /// The Today tab of the phone returns to its note like the other tabs: it opens it without a list, so the mode
    /// stays. Another daily note is a new one and gets the default.
    @Test func returningToTheDailyNoteKeepsTheMode() async throws {
        let folder = try vault()
        try folder.write("Journal/2026-01-01.md", "# Day\n")
        defer { withExtendedLifetime(folder) {} }
        let session = try await opened(folder, "Journal/2026-01-01.md")
        defer { session.stop() }
        let count = session.noteOpenCount
        session.open("Journal/2026-01-01.md")
        #expect(session.noteOpenCount == count)
        #expect(session.editorRequestCount == 0)
    }

    /// A note made for a tab of the phone that is not on screen waits there with its editor request: another note
    /// opened meanwhile must not take it, and it must still open in the editor later.
    @Test func theEditorRequestOfAParkedNoteStaysWithIt() async throws {
        let folder = try vault()
        try folder.write("Templates/Meeting.md", "agenda\n")
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        var rule = OpenedNoteModeRule()
        var parked: String?
        let inactive = OpenOwner(isActive: { false }, park: { path, _ in parked = path })
        let model = session.newItemModel(.template("Templates/Meeting.md"))
        model.name = "Monday"
        _ = await OpenOwner.run(inactive) { await model.create() }
        let made = try #require(parked)

        let other = mode(
            after: { session.openFromList("B.md", besideList: false) { session.select("B.md") } },
            in: session, rule: &rule, current: .editor)
        #expect(other == .preview)
        let back = mode(after: { session.open(made) }, in: session, rule: &rule, current: other)
        #expect(back == .editor)
    }
}
