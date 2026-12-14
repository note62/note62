import CoreGraphics
import Testing

@testable import SharedUI

@Suite struct SidebarLayoutTests {
    private typealias Layout = SidebarLayout<String>

    private func docked(_ section: String = "files") -> Layout { Layout(isDocked: true, section: section) }
    private func hidden(_ section: String = "files") -> Layout { Layout(isDocked: false, section: section) }
    private func layer(_ section: String = "files") -> Layout {
        Layout(isDocked: false, section: section, layerOpen: true)
    }

    @Test func aDockedPanelNeverHasALayer() {
        let layout = Layout(isDocked: true, section: "files", layerOpen: true)
        #expect(!layout.layerOpen)
    }

    @Test func dockedTapOnTheShownSectionKeepsThePanel() {
        var layout = docked()
        layout.tapSection("files")
        #expect(layout.isDocked)
        #expect(!layout.layerOpen)
        #expect(layout.shownSection == "files")
    }

    @Test func unpinHidesTheDockedPanelWithoutALayer() {
        var layout = docked()
        layout.unpin()
        #expect(!layout.isDocked)
        #expect(!layout.layerOpen)
        #expect(layout.shownSection == nil)
        layout.tapSection("files")
        #expect(layout.layerOpen)
        #expect(!layout.isDocked)
    }

    @Test func dockedTapOnAnotherSectionSwitchesIt() {
        var layout = docked()
        layout.tapSection("tasks")
        #expect(layout.isDocked)
        #expect(layout.section == "tasks")
        #expect(layout.shownSection == "tasks")
    }

    @Test func hiddenTapOpensTheLayerWithoutDocking() {
        var layout = hidden()
        layout.tapSection("tags")
        #expect(!layout.isDocked)
        #expect(layout.layerOpen)
        #expect(layout.shownSection == "tags")
    }

    @Test func hiddenTapOnTheSameSectionClosesTheLayer() {
        var layout = layer("tasks")
        layout.tapSection("tasks")
        #expect(!layout.layerOpen)
        #expect(!layout.isDocked)
        #expect(layout.shownSection == nil)
    }

    @Test func hiddenTapOnAnotherSectionSwitchesTheLayer() {
        var layout = layer("files")
        layout.tapSection("tags")
        #expect(layout.layerOpen)
        #expect(layout.section == "tags")
    }

    @Test func aClosedLayerRemembersTheSectionButOpensOnTheSameIcon() {
        var layout = layer("tasks")
        layout.clickOutside()
        layout.tapSection("tasks")
        #expect(layout.layerOpen)
    }

    @Test func theShortcutDocksAHiddenPanelAndClosesTheLayer() {
        var layout = layer("tasks")
        layout.toggleDocked()
        #expect(layout.isDocked)
        #expect(!layout.layerOpen)
        #expect(layout.section == "tasks")
    }

    @Test func theShortcutHidesADockedPanel() {
        var layout = docked()
        layout.toggleDocked()
        #expect(!layout.isDocked)
        #expect(!layout.layerOpen)
    }

    @Test func thePinDocksThePanelWithTheSectionOfTheLayer() {
        var layout = layer("tags")
        layout.pin()
        #expect(layout.isDocked)
        #expect(!layout.layerOpen)
        #expect(layout.section == "tags")
    }

    @Test func revealOpensTheLayerOfAHiddenPanelAndDoesNotDockIt() {
        var layout = hidden("tasks")
        layout.reveal("files")
        #expect(layout.layerOpen)
        #expect(!layout.isDocked)
        #expect(layout.section == "files")
    }

    @Test func revealSwitchesTheSectionOfADockedPanel() {
        var layout = docked("tasks")
        layout.reveal("files")
        #expect(layout.isDocked)
        #expect(!layout.layerOpen)
        #expect(layout.section == "files")
    }

    @Test func openingAnItemClosesTheLayerOnly() {
        var layout = layer("files")
        layout.contentChanged()
        #expect(!layout.layerOpen)
        #expect(!layout.isDocked)
        var dockedLayout = docked()
        dockedLayout.contentChanged()
        #expect(dockedLayout == docked())
    }

    @Test func aClickOutsideClosesTheLayer() {
        var layout = layer()
        layout.clickOutside()
        #expect(!layout.layerOpen)
    }

    @Test func escapeClosesTheLayer() {
        var layout = layer()
        let handled = layout.escape(isEditingInside: false)
        #expect(handled)
        #expect(!layout.layerOpen)
    }

    @Test func escapeDuringARenameLeavesTheLayerOpen() {
        var layout = layer()
        let handled = layout.escape(isEditingInside: true)
        #expect(!handled)
        #expect(layout.layerOpen)
    }

    @Test func escapeWithoutALayerIsNotHandled() {
        var layout = docked()
        let dockedHandled = layout.escape(isEditingInside: false)
        var hiddenLayout = hidden()
        let hiddenHandled = hiddenLayout.escape(isEditingInside: false)
        #expect(!dockedHandled)
        #expect(!hiddenHandled)
    }

    @Test func closingTheLayerKeepsTheDockedStateAndSection() {
        var layout = layer("tags")
        layout.closeLayer()
        #expect(layout == hidden("tags"))
    }

    /// The layer at x 40...280 and y 26...700 of a window 1000 high (the status bar is the 26 points below).
    private let frame = CGRect(x: 40, y: 26, width: 240, height: 674)

    @Test func aClickInsideTheLayerIsNotOutside() {
        #expect(!Layout.isOutside(CGPoint(x: 100, y: 300), layer: frame))
    }

    @Test func aClickInTheStatusBarBelowTheLayerIsOutside() {
        #expect(Layout.isOutside(CGPoint(x: 100, y: 10), layer: frame))
    }

    @Test func aClickInTheRibbonAtAnyHeightIsNotOutside() {
        #expect(!Layout.isOutside(CGPoint(x: 20, y: 300), layer: frame))
        #expect(!Layout.isOutside(CGPoint(x: 20, y: 10), layer: frame))
    }

    @Test func aClickToTheRightOfTheLayerIsOutside() {
        #expect(Layout.isOutside(CGPoint(x: 400, y: 300), layer: frame))
    }
}
