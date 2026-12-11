import Foundation
import Testing

@testable import SharedUI

@MainActor
@Suite struct QuickOpenModelTests {
    private let candidates = [
        QuickOpenCandidate(path: "Inbox.md", title: "Inbox"),
        QuickOpenCandidate(path: "Projects/Garden/Plan.md", title: "Garden Plan", aliases: ["Zahrada"]),
        QuickOpenCandidate(path: "Projects/Overview.md", title: "Overview"),
        QuickOpenCandidate(path: "Journal/Úkoly.md", title: "Úkoly na týden"),
        QuickOpenCandidate(path: "Plans.md", title: "Plans"),
    ]

    @Test func emptyQueryListsRecentsFirstThenTitles() {
        let model = QuickOpenModel(candidates: candidates, recents: ["Projects/Overview.md", "Plans.md"])
        #expect(
            model.results.map(\.path) == [
                "Projects/Overview.md", "Plans.md", "Projects/Garden/Plan.md", "Inbox.md", "Journal/Úkoly.md",
            ])
        #expect(model.results.map(\.isRecent) == [true, true, false, false, false])
        #expect(model.selected?.path == "Projects/Overview.md")
    }

    @Test func emptyQueryWithoutRecentsSortsByTitle() {
        let model = QuickOpenModel(candidates: candidates)
        #expect(model.results.first?.title == "Garden Plan")
        #expect(model.results.count == 5)
        #expect(!model.canCreate)
    }

    @Test func ignoresCaseAndDiacritics() {
        let model = QuickOpenModel(candidates: candidates)
        model.query = "ukoly"
        #expect(model.results.map(\.path) == ["Journal/Úkoly.md"])
        model.query = "ÚKOLY"
        #expect(model.results.map(\.path) == ["Journal/Úkoly.md"])
    }

    @Test func exactNameBeatsPrefixBeatsInnerMatch() {
        let notes = [
            QuickOpenCandidate(path: "Weekly planning.md", title: "Weekly planning"),
            QuickOpenCandidate(path: "Planning.md", title: "Planning"),
            QuickOpenCandidate(path: "Plan.md", title: "Plan"),
            QuickOpenCandidate(path: "x/Big plan.md", title: "Big plan"),
        ]
        let model = QuickOpenModel(candidates: notes)
        model.query = "plan"
        #expect(model.results.map(\.title) == ["Plan", "Planning", "Big plan", "Weekly planning"])
    }

    @Test func fuzzyLettersAndSeveralWords() {
        let model = QuickOpenModel(candidates: candidates)
        model.query = "gpl"
        #expect(model.results.map(\.title) == ["Garden Plan"])
        model.query = "garden plan"
        #expect(model.results.map(\.title) == ["Garden Plan"])
        // Words may match the path.
        model.query = "projects over"
        #expect(model.results.map(\.title) == ["Overview"])
    }

    @Test func findsByAlias() {
        let model = QuickOpenModel(candidates: candidates)
        model.query = "zahrada"
        #expect(model.results.map(\.path) == ["Projects/Garden/Plan.md"])
        #expect(model.results.first?.matchedAlias == "Zahrada")
        model.query = "garden"
        #expect(model.results.first?.matchedAlias == nil)
    }

    @Test func recentNoteWinsAnEqualMatch() {
        let both = [
            QuickOpenCandidate(path: "A/Note.md", title: "Note"),
            QuickOpenCandidate(path: "B/Note.md", title: "Note"),
        ]
        let model = QuickOpenModel(candidates: both, recents: ["B/Note.md"])
        model.query = "note"
        #expect(model.results.map(\.path) == ["B/Note.md", "A/Note.md"])
    }

    @Test func nothingMatchesOffersCreating() {
        let model = QuickOpenModel(candidates: candidates)
        model.query = "  zzzz "
        #expect(model.results.isEmpty)
        #expect(model.canCreate)
        #expect(model.trimmedQuery == "zzzz")
        #expect(model.selected == nil)
    }

    @Test func selectionStaysInRangeAndFollowsTheNote() {
        let model = QuickOpenModel(candidates: candidates)
        model.moveSelection(by: -3)
        #expect(model.selectedIndex == 0)
        model.moveSelection(by: 2)
        #expect(model.selectedIndex == 2)
        model.moveSelection(by: 99)
        #expect(model.selectedIndex == 4)
        let path = model.selected?.path
        // New candidates keep the selection on the same note.
        model.setCandidates(candidates + [QuickOpenCandidate(path: "A.md", title: "A")])
        #expect(model.selected?.path == path)
    }

    @Test func limitsTheList() {
        let many = (0..<200).map { QuickOpenCandidate(path: "n\($0).md", title: "Note \($0)") }
        let model = QuickOpenModel(candidates: many, limit: 20)
        #expect(model.results.count == 20)
    }
}

@MainActor
@Suite struct CommandPaletteModelTests {
    private func commands(_ log: Log) -> [PaletteCommand] {
        [
            PaletteCommand(id: "new", title: "New Note", shortcut: "⌘N") { log.ran.append("new") },
            PaletteCommand(id: "open", title: "Open Folder…") { log.ran.append("open") },
            PaletteCommand(id: "split", title: "Show Side by Side") { log.ran.append("split") },
            PaletteCommand(id: "off", title: "Disabled Command", isEnabled: false) { log.ran.append("off") },
        ]
    }

    final class Log: @unchecked Sendable { var ran: [String] = [] }

    @Test func listsEnabledCommandsByTitle() {
        let model = CommandPaletteModel(commands: commands(Log()))
        #expect(model.results.map(\.id) == ["new", "open", "split"])
    }

    @Test func filtersFuzzilyIgnoringDiacritics() {
        let model = CommandPaletteModel(commands: commands(Log()))
        model.query = "side"
        #expect(model.results.map(\.id) == ["split"])
        model.query = "nwn"
        #expect(model.results.map(\.id) == ["new"])
        model.query = "zzz"
        #expect(model.results.isEmpty)
        #expect(model.selected == nil)
    }

    @Test func recentCommandsComeFirstAndRunIsRemembered() {
        var saved: [String] = []
        let model = CommandPaletteModel(commands: commands(Log()), recent: ["split"]) { saved = $0 }
        #expect(model.results.map(\.id) == ["split", "new", "open"])
        model.select(2)
        let command = model.runSelected()
        #expect(command?.id == "open")
        #expect(saved == ["open", "split"])
    }

    @Test func runningPerformsTheAction() {
        let log = Log()
        let model = CommandPaletteModel(commands: commands(log))
        model.moveSelection(by: 1)
        model.runSelected()?.perform()
        #expect(log.ran == ["open"])
    }
}
