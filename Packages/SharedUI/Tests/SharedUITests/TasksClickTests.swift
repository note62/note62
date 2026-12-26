import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A click on Tasks in the ribbon or the rail chooses Today (#1330, docs/09).
@Suite struct TasksClickTests {
    private typealias Layout = SidebarLayout<String>

    private static let otherViews: [TaskViewKind?] = [nil, .byArea, .overdue, .upcoming, .tag("a")]

    @Test(arguments: otherViews) func aClickOpensTheColumnAndChoosesToday(shown: TaskViewKind?) {
        for isDocked in [true, false] {
            var layout = Layout(isDocked: isDocked, section: "files")
            let chose1 = layout.tapTasks("tasks", shown: shown)
            #expect(chose1)
            #expect(layout.shownSection == "tasks")
            #expect(layout.isDocked == isDocked)
        }
    }

    @Test(arguments: otherViews) func aSecondClickWithAnotherViewKeepsTheLayer(shown: TaskViewKind?) {
        var layout = Layout(isDocked: false, section: "tasks", layerOpen: true)
        let chose2 = layout.tapTasks("tasks", shown: shown)
        #expect(chose2)
        #expect(layout.layerOpen)
    }

    @Test func aClickWithTodayShownDoesWhatItDidBefore() {
        var open = Layout(isDocked: false, section: "tasks", layerOpen: true)
        let chose3 = open.tapTasks("tasks", shown: .today)
        #expect(!chose3)
        #expect(!open.layerOpen)
        var closed = Layout(isDocked: false, section: "files")
        let chose4 = closed.tapTasks("tasks", shown: .today)
        #expect(!chose4)
        #expect(closed.shownSection == "tasks")
        var docked = Layout(isDocked: true, section: "tasks")
        let chose5 = docked.tapTasks("tasks", shown: .today)
        #expect(!chose5)
        #expect(docked.shownSection == "tasks")
    }

    @Test func theRailKeepsAColumnOverTheNoteWhileAnotherViewIsChosen() {
        let shown = { (column: Bool, view: TaskViewKind) in
            TabletColumnArrangement.isShown(
                afterChoosing: .tasks, shown: column, section: .tasks, tasks: view)
        }
        #expect(shown(true, .overdue))
        #expect(shown(false, .overdue))
        #expect(!shown(true, .today))
        #expect(shown(false, .today))
        // The view of tasks says nothing about the other places.
        #expect(!TabletColumnArrangement.isShown(afterChoosing: .tags, shown: true, section: .tags, tasks: .overdue))
    }

    /// The list of habits takes the place of Today, whose name stays chosen under it: Tasks brings Today back.
    @Test func theRailLeavesTheListOfHabits() {
        let shown = { (column: Bool, habits: Bool) in
            TabletColumnArrangement.isShown(
                afterChoosing: .tasks, shown: column, section: .tasks, tasks: .today, habits: habits)
        }
        #expect(shown(true, true))
        #expect(shown(false, true))
        #expect(!shown(true, false))
        #expect(!TabletColumnArrangement.isShown(afterChoosing: .tags, shown: true, section: .tags, habits: true))
    }

    /// A view asked for by name opens as named, and a restored window keeps the view it had.
    @MainActor @Test func otherEntriesAndARestoreKeepTheNamedView() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let store = MemoryWorkspaceStore()
        let vault = try Vault.open(at: folder.url)
        let before = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), workspaceStore: store)
        await before.start()
        before.open("A.md")
        before.showTaskView(.today)
        before.showTaskView(.overdue)
        #expect(before.taskView?.kind == .overdue)
        before.stop()
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), workspaceStore: store)
        await session.start()
        defer { session.stop() }
        #expect(session.taskView?.kind == .overdue)
        // The note opened before the view is still in its tab.
        #expect(session.tabs.contains { $0.path == "A.md" })
    }
}
