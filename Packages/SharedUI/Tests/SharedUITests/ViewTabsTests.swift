import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
private func viewSession(_ folder: TempFolder) async throws -> VaultSession {
    let session = VaultSession(
        vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
        autosaveDelay: .milliseconds(60))
    await session.start()
    return session
}

@MainActor
@Suite struct ViewTabsTests {
    @Test func choosingAnotherTagKeepsTheTabInStepWithTheView() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await viewSession(folder)
        defer { session.stop() }
        session.showTaskView(.tag("a"))
        session.taskView?.selectedTag = "b"
        #expect(session.activeTab?.view == .tasks(.tag("b")))
        #expect(session.tabs.count == 1)
        // The sidebar finds the tab that shows the tag now instead of opening another one.
        session.open("A.md", inNewTab: true)
        session.showTaskView(.tag("b"))
        #expect(session.tabs.count == 2)
        #expect(session.activeTab?.view == .tasks(.tag("b")))
        // Activating the tab again shows the tag it shows, not the first one it opened.
        session.activateTab(session.tabs[1].id)
        session.activateTab(session.tabs[0].id)
        #expect(session.taskView?.kind == .tag("b"))
    }

    @Test func theBoardAndTheCalendarOfTheRibbonAreOpenedOnce() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await viewSession(folder)
        defer { session.stop() }
        session.openFixedView(.taskBoard)
        session.openFixedView(.calendar)
        #expect(session.tabs.count == 2)
        session.openFixedView(.taskBoard)
        #expect(session.tabs.count == 2)
        guard case .draft(let id)? = session.activeTab?.view else {
            Issue.record("the board is not the active tab")
            return
        }
        if case .kanban? = session.draftModel(id)?.definition.layout {} else { Issue.record("not a board") }
        session.openFixedView(.calendar)
        #expect(session.tabs.count == 2)
    }

    @Test func choosingATagThatAnotherTabShowsMergesTheTabs() async throws {
        let folder = try TempFolder()
        let session = try await viewSession(folder)
        defer { session.stop() }
        session.showTaskView(.tag("a"))
        session.showTaskView(.tag("b"))
        #expect(session.tabs.count == 2)
        session.taskView?.selectedTag = "a"
        #expect(session.tabs.map(\.view) == [.tasks(.tag("a"))])
    }

    @Test func aDraftViewGetsTheIndexThatOpenedWhileItWasHidden() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.index != nil)
        let real = session.index
        session.index = nil
        session.openNewView(.table)
        let draftTab = try #require(session.activeTabID)
        #expect(session.openView?.index == nil)
        session.open("A.md", inNewTab: true)
        session.index = real
        session.activateTab(draftTab)
        #expect(session.openView?.index != nil)
    }
}
