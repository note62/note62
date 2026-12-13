import Testing

@testable import SharedUI

@Suite struct TaskNoteLinkTests {
    @Test func aNoteInTheRootHasOnlyItsName() {
        let link = TaskNoteLink(notePath: "Plan.md")
        #expect(link.folder == nil && link.folderPrefix == nil)
        #expect(link.name == "Plan" && link.text == "Plan" && link.fullPath == "Plan")
    }

    @Test func aNoteInAFolderHasTheFolderAndTheName() {
        let link = TaskNoteLink(notePath: "Projekty/Nová aplikace.md")
        #expect(link.folder == "Projekty" && link.folderPrefix == "Projekty/")
        #expect(link.name == "Nová aplikace")
        #expect(link.text == "Projekty/Nová aplikace" && link.fullPath == "Projekty/Nová aplikace")
    }

    @Test func aDeeperPathShowsOnlyTheImmediateParentButKeepsTheWholePath() {
        let link = TaskNoteLink(notePath: "Areas/Work/Projects/Plan.md")
        #expect(link.text == "Projects/Plan")
        #expect(link.fullPath == "Areas/Work/Projects/Plan")
    }

    @Test func onlyTheMarkdownExtensionIsDropped() {
        #expect(TaskNoteLink(notePath: "A/v1.2.md").name == "v1.2")
        #expect(TaskNoteLink(notePath: "A/data.txt").name == "data.txt")
    }

    @MainActor @Test func aRowBuildsTheLinkFromTheNotePath() async throws {
        let folder = try TempFolder()
        try folder.write("Projekty/Nová aplikace.md", "- [ ] one @2000-01-01\n")
        try folder.write("Root.md", "- [ ] two @2000-01-01\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .overdue)
        await model.reload()
        let texts = model.sections.flatMap(\.rows).map(\.noteLink.text)
        #expect(Set(texts) == ["Projekty/Nová aplikace", "Root"])
    }
}
