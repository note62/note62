import Testing

@testable import SharedUI

@Suite struct NoteTabMemoryTests {
    private enum Tab: Hashable, Sendable { case notes, tasks, search }

    @Test func aTabGetsBackItsOwnNote() {
        var memory = NoteTabMemory<Tab>()
        memory.record("A.md", for: .notes)
        memory.record("Dir/B.md", for: .tasks)
        #expect(memory.noteToOpen(whenChoosing: .notes, current: "Dir/B.md") == "A.md")
        #expect(memory.noteToOpen(whenChoosing: .tasks, current: "A.md") == "Dir/B.md")
        #expect(memory.noteToOpen(whenChoosing: .search, current: "A.md") == nil)
    }

    @Test func nothingIsOpenedWhenTheNoteIsOpenAlready() {
        var memory = NoteTabMemory<Tab>()
        memory.record("Dir/A.md", for: .notes)
        #expect(memory.noteToOpen(whenChoosing: .notes, current: "Dir/A.md") == nil)
    }

    @Test func aTabBackAtItsListForgetsItsNote() {
        var memory = NoteTabMemory<Tab>()
        memory.record("A.md", for: .tasks)
        memory.record(nil, for: .tasks)
        #expect(memory.path(for: .tasks) == nil)
        #expect(memory.noteToOpen(whenChoosing: .tasks, current: "B.md") == nil)
    }

    @Test func aDeletedNoteIsForgottenByEveryTab() {
        var memory = NoteTabMemory<Tab>()
        memory.record("A.md", for: .notes)
        memory.record("A.md", for: .search)
        memory.record("B.md", for: .tasks)
        memory.forget("A.md")
        #expect(memory.path(for: .notes) == nil)
        #expect(memory.path(for: .search) == nil)
        #expect(memory.path(for: .tasks) == "B.md")
    }

    @Test func aTabFollowsTheNoteItShowsNotesOpenedFromIt() {
        var memory = NoteTabMemory<Tab>()
        memory.record("A.md", for: .notes)
        memory.noteChanged(to: "B.md", in: .notes)
        #expect(memory.path(for: .notes) == "B.md")
        #expect(memory.noteToOpen(whenChoosing: .notes, current: "C.md") == "B.md")
    }

    @Test func aTabAtItsListDoesNotTakeANoteThatWasOpenedElsewhere() {
        var memory = NoteTabMemory<Tab>()
        memory.noteChanged(to: "B.md", in: .tasks)
        #expect(memory.path(for: .tasks) == nil)
        memory.record("A.md", for: .search)
        memory.noteChanged(to: nil, in: .search)
        #expect(memory.path(for: .search) == "A.md")
    }

    @Test func aNoteThatIsGoneIsForgottenAndTheTabGoesBackToItsList() {
        var memory = NoteTabMemory<Tab>()
        memory.record("B.md", for: .tasks)
        let result = memory.restoration(whenChoosing: .tasks, current: "A.md", exists: { $0 != "B.md" })
        #expect(result == .unavailable)
        #expect(memory.path(for: .tasks) == nil)
        // Choosing it again has nothing to restore.
        #expect(memory.restoration(whenChoosing: .tasks, current: "A.md", exists: { _ in false }) == .nothing)
    }

    @Test func aNoteThatIsThereIsOpenedAgain() {
        var memory = NoteTabMemory<Tab>()
        memory.record("B.md", for: .search)
        #expect(memory.restoration(whenChoosing: .search, current: "A.md", exists: { _ in true }) == .open("B.md"))
        #expect(memory.restoration(whenChoosing: .search, current: "B.md", exists: { _ in true }) == .nothing)
        #expect(memory.restoration(whenChoosing: .notes, current: "A.md", exists: { _ in true }) == .nothing)
    }
}
