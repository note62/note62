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
}
