import Foundation
import Testing

@testable import SharedUI

@MainActor
private func model(in place: SidePanelPlace, showing part: SidePanelPart? = nil) -> SidePanelModel {
    let model = SidePanelModel()
    model.move(to: place, hasNote: true)
    if let part { model.show(part) }
    return model
}

@MainActor
struct SidePanelTests {
    @Test func aPanelNeedsRoomForTheNoteAndThePanel() {
        #expect(SidePanelPolicy.place(isPhone: false, isRegularWidth: true, windowWidth: 1194) == .panel)
        #expect(SidePanelPolicy.place(isPhone: false, isRegularWidth: true, windowWidth: 740) == .panel)
        #expect(SidePanelPolicy.place(isPhone: false, isRegularWidth: true, windowWidth: 739) == .sheet)
        #expect(SidePanelPolicy.place(isPhone: false, isRegularWidth: false, windowWidth: 1000) == .sheet)
        #expect(SidePanelPolicy.place(isPhone: true, isRegularWidth: true, windowWidth: 956) == .sheet)
        #expect(SidePanelPolicy.place(isPhone: false, isRegularWidth: true, windowWidth: nil) == nil)
    }

    @Test(arguments: SidePanelPart.allCases)
    func anOpenPartMovesWithTheWidthOfTheWindow(_ part: SidePanelPart) {
        let panel = model(in: .panel, showing: part)
        #expect(panel.panelPart == part)
        #expect(panel.sheetPart == nil)
        panel.move(to: .sheet, hasNote: true)
        #expect(panel.sheetPart == part)
        #expect(panel.panelPart == nil)
        panel.move(to: .panel, hasNote: true)
        #expect(panel.panelPart == part)
    }

    @Test func aPartWithNothingToShowInASheetWaitsForThePanel() {
        let panel = model(in: .panel, showing: .outline)
        panel.move(to: .sheet, hasNote: false)
        #expect(panel.sheetPart == nil)
        // A note opened in the narrow window does not bring a sheet up by itself.
        panel.noteChanged()
        #expect(panel.sheetPart == nil)
        panel.move(to: .panel, hasNote: true)
        #expect(panel.panelPart == .outline)

        let agent = model(in: .panel, showing: .agent)
        agent.move(to: .sheet, hasNote: false)
        #expect(agent.sheetPart == .agent)
    }

    @Test func theShortcutShowsAPartAndHidesTheShownOne() {
        for place in [SidePanelPlace.panel, .sheet] {
            let panel = model(in: place)
            panel.toggle(.links)
            #expect(panel.isOpen && panel.part == .links)
            panel.toggle(.properties)
            #expect(panel.isOpen && panel.part == .properties)
            panel.toggle(.properties)
            #expect(!panel.isOpen)
        }
    }

    @Test func thePanelStaysForAnotherNoteAndASheetOfTheNoteCloses() {
        let panel = model(in: .panel, showing: .properties)
        panel.noteChanged()
        #expect(panel.panelPart == .properties)

        let sheet = model(in: .sheet, showing: .links)
        sheet.noteChanged()
        #expect(sheet.sheetPart == nil)

        // The sheet of the properties follows its note and closes itself.
        let properties = model(in: .sheet, showing: .properties)
        properties.addedName = "due"
        properties.noteChanged(renamed: true)
        #expect(properties.sheetPart == .properties && properties.addedName == "due")

        let agent = model(in: .sheet, showing: .agent)
        agent.noteChanged()
        #expect(agent.sheetPart == .agent)
    }

    @Test func theNameOfANewPropertySurvivesAResizeButNotAnotherNote() {
        let panel = model(in: .panel, showing: .properties)
        panel.addedKind = .date
        panel.addedName = "due"
        panel.move(to: .sheet, hasNote: true)
        panel.move(to: .panel, hasNote: true)
        #expect(panel.addedKind == .date && panel.addedName == "due")
        panel.noteChanged()
        #expect(panel.addedKind == nil && panel.addedName.isEmpty)
    }

    @Test func whatIsNotANoteAndWhatIsNotOpenSayWhatTheMacSays() {
        #expect(SidePanelContent.of(.links, hasNote: true, showsNonNote: false) == .part)
        #expect(SidePanelContent.of(.links, hasNote: false, showsNonNote: false) == .noNote)
        #expect(SidePanelContent.of(.properties, hasNote: true, showsNonNote: true) == .notANote)
        #expect(SidePanelContent.of(.agent, hasNote: false, showsNonNote: true) == .part)
    }

    @Test func aNoteThatGetsLockedLeavesThePanelAndDropsWhatWasTyped() async throws {
        let folder = try lockNotesFolder()
        try folder.write("Secret.md", "---\ntitle: Plan\n---\n")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.open("Secret.md")
        #expect(await eventually { session.openNote != nil })
        let properties = NotePropertiesModel()
        properties.read(session.openNote)
        let title = try #require(properties.state.properties.first { $0.key == "title" })
        properties.type("Typed", in: title)
        let panel = model(in: .panel, showing: .properties)

        try await session.lockNote("Secret.md")
        session.lockNotes()
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.note == .locked(path: "Secret.md.n62lock") })
        panel.noteChanged()
        properties.commitAll(in: session)
        properties.read(session.openNote)

        #expect(panel.panelPart == .properties)
        let content = SidePanelContent.of(
            .properties, hasNote: session.openNote != nil, showsNonNote: session.showsNonNote)
        #expect(content == .noNote)
        #expect(properties.state.properties.isEmpty)
        #expect(!folder.exists("Secret.md"))
    }

    @Test func aRenameIsToldApartFromAnotherNote() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "A\n")
        try folder.write("B.md", "B\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        #expect(session.hasNoteForPanel)
        #expect(!session.isRename(from: "A.md", to: "B.md"))
        #expect(!session.isRename(from: nil, to: "A.md"))
        let rename = try #require(session.renameModel(for: "A.md"))
        rename.name = "C"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        #expect(await eventually { session.openNote?.path == "C.md" })
        #expect(session.isRename(from: "A.md", to: "C.md"))
    }

    @Test func lockingANoteKeepsItsPathButTakesItFromThePanel() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Public.md")
        try await session.locks.unlock(password: "pw")
        session.open("Public.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        #expect(session.hasNoteForPanel)

        #expect(session.lockNotes())
        #expect(session.openNotePath == "Public.md.n62lock")
        #expect(!session.hasNoteForPanel)
    }

    @Test func theWindowRemembersThePanel() {
        let panel = model(in: .panel, showing: .links)
        panel.resize(to: 420)
        panel.resize(to: 40)
        let restored = SidePanelModel()
        let memory = SidePanelMemory(stored: panel.memory.stored)
        #expect(memory == SidePanelMemory(isOpen: true, part: .links, width: 420))
        if let memory { restored.restore(memory) }
        // Not measured yet or narrow: no sheet over the note at the start.
        #expect(restored.sheetPart == nil)
        #expect(restored.memory == panel.memory)
        restored.move(to: .panel, hasNote: false)
        #expect(restored.panelPart == .links)
        #expect(restored.width == 420)
    }

    @Test func aDamagedMemoryIsIgnored() {
        #expect(SidePanelMemory(stored: "") == nil)
        #expect(SidePanelMemory(stored: "1,nothing,300") == nil)
        #expect(SidePanelMemory(stored: "0,agent,9999")?.width == 480)
    }
}
