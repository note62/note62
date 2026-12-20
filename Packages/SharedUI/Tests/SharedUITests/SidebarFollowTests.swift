import Foundation
import Testing

@testable import SharedUI

@Suite struct SidebarFollowTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func contentDecidesTheArea() {
        #expect(ActiveContent.note.area(current: .tasks) == .files)
        #expect(ActiveContent.attachment.area(current: .views) == .files)
        #expect(ActiveContent.taskView.area(current: .files) == .tasks)
        #expect(ActiveContent.view(showsTasks: false).area(current: .tasks) == .views)
        #expect(ActiveContent.none.area(current: .tasks) == nil)
    }

    @Test func aViewOverTasksStaysInTasksWhenThePanelIsThere() {
        let content = ActiveContent.view(showsTasks: true)
        #expect(content.area(current: .tasks) == .tasks)
        #expect(content.area(current: .files) == .views)
        #expect(content.area(current: .views) == .views)
        #expect(content.area(current: nil) == .views)
    }

    @Test func aChangeOfContentMovesThePanel() {
        let follow = SidebarFollow()
        #expect(follow.areaAfterContentChange(.note, current: .tasks, at: start) == .files)
        #expect(follow.areaAfterContentChange(.taskView, current: .files, at: start) == .tasks)
        #expect(follow.areaAfterContentChange(.none, current: .files, at: start) == nil)
    }

    @Test func contentOpenedFromThePanelDoesNotMoveIt() {
        var follow = SidebarFollow()
        follow.panelUsed(at: start)
        let soon = start.addingTimeInterval(SidebarFollow.panelGrace / 2)
        #expect(follow.areaAfterContentChange(.note, current: .tasks, at: soon) == nil)
    }

    @Test func aChangeLongAfterTheLastUseOfThePanelMovesIt() {
        var follow = SidebarFollow()
        follow.panelUsed(at: start)
        let later = start.addingTimeInterval(SidebarFollow.panelGrace + 0.1)
        #expect(follow.areaAfterContentChange(.note, current: .tasks, at: later) == .files)
    }

    @Test func aSearchOpenedFromTheRibbonDoesNotHoldThePanel() {
        var follow = SidebarFollow()
        follow.searchOverlayChanged(isOpen: true, at: start)
        follow.searchOverlayChanged(isOpen: false, at: start)
        let soon = start.addingTimeInterval(SidebarFollow.panelGrace / 2)
        #expect(follow.areaAfterContentChange(.note, current: .tasks, at: soon) == .files)
    }

    @Test func aSearchStartedFromThePanelHoldsItUntilItCloses() {
        var follow = SidebarFollow()
        follow.searchStartedFromPanel()
        follow.searchOverlayChanged(isOpen: true, at: start)
        follow.searchOverlayChanged(isOpen: false, at: start)
        let soon = start.addingTimeInterval(SidebarFollow.panelGrace / 2)
        #expect(follow.areaAfterContentChange(.note, current: .tasks, at: soon) == nil)
        // The next search, opened from elsewhere, does not inherit it.
        let later = start.addingTimeInterval(10)
        follow.searchOverlayChanged(isOpen: true, at: later)
        follow.searchOverlayChanged(isOpen: false, at: later)
        #expect(follow.areaAfterContentChange(.note, current: .tasks, at: later.addingTimeInterval(0.1)) == .files)
    }

    @Test func aClickIntoTheContentMovesThePanelAfterOpeningFromIt() {
        var follow = SidebarFollow()
        follow.panelUsed(at: start)
        #expect(follow.areaAfterContentClick(.note, current: .tasks) == .files)
        #expect(follow.areaAfterContentClick(.none, current: .tasks) == nil)
    }

    @Test func followingChangesOnlyTheSectionOfTheLayout() {
        var hidden = SidebarLayout<String>(isDocked: false, section: "tasks")
        hidden.follow("files")
        #expect(hidden.section == "files")
        #expect(!hidden.isDocked)
        #expect(!hidden.layerOpen)
        var layer = SidebarLayout<String>(isDocked: false, section: "tasks", layerOpen: true)
        layer.follow("files")
        #expect(layer.layerOpen)
        var docked = SidebarLayout<String>(isDocked: true, section: "tasks")
        docked.follow("files")
        #expect(docked.isDocked)
        #expect(docked.shownSection == "files")
    }
}

@MainActor @Suite struct RevealActiveFileTests {
    @Test func theOpenNoteIsSelectedAndItsFoldersOpenWithoutOpeningAnything() async throws {
        let folder = try TempFolder()
        try folder.write("A/B/Note.md", "# Note\n")
        try folder.write("Other.md", "# Other\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.open("A/B/Note.md")
        session.select("A")
        session.collapseAll()
        #expect(session.selection == "A")
        let tabs = session.tabs.count
        session.revealActiveFileInTree()
        #expect(session.selection == "A/B/Note.md")
        #expect(session.expanded.contains("A/B"))
        #expect(session.tabs.count == tabs)
    }

    // MARK: Classifying the hits

    private let panelRect = CGRect(x: 0, y: 0, width: 100, height: 400)
    private let contentRect = CGRect(x: 100, y: 0, width: 400, height: 400)
    private let tabBar = CGRect(x: 100, y: 360, width: 400, height: 40)

    @Test func aHitIsPanelOrContent() {
        let hit = { (x: Double, y: Double) in
            PanelHit.classify(
                CGPoint(x: x, y: y), panel: panelRect, content: contentRect, excluded: [tabBar], overlayActive: false)
        }
        #expect(hit(50, 50) == .panel)
        #expect(hit(300, 50) == .content)
        #expect(hit(600, 50) == .other)
    }

    @Test func aHiddenPanelStillSeesTheContentClicks() {
        let hit = PanelHit.classify(
            CGPoint(x: 300, y: 50), panel: nil, content: contentRect, excluded: [tabBar], overlayActive: false)
        #expect(hit == .content)
    }

    @Test func theTabBarAndAnOverlayAreNoContentClicks() {
        let onTab = PanelHit.classify(
            CGPoint(x: 300, y: 380), panel: panelRect, content: contentRect, excluded: [tabBar],
            overlayActive: false)
        #expect(onTab == .other)
        let underOverlay = PanelHit.classify(
            CGPoint(x: 300, y: 50), panel: panelRect, content: contentRect, excluded: [tabBar], overlayActive: true)
        #expect(underOverlay == .other)
    }
}
