#if canImport(AppKit) || canImport(UIKit)
import Foundation
import Testing

#if canImport(AppKit)
import AppKit
#endif

@testable import EditorKit

private let table = "| a | b |\n| - | - |\n| 1 | 2 |\n"

/// Records what is asked of the text.
@MainActor private final class MenuBuffer: EditorBuffer {
    var text: String
    var selection: NSRange
    private(set) var commands: [TextEdit] = []

    init(_ text: String, caretAt caret: Int) {
        self.text = text
        selection = NSRange(location: caret, length: 0)
    }

    func currentSelection() -> NSRange? { selection }
    func applyCommand(_ edit: TextEdit) { commands.append(edit) }
    func applyUserEdit(_ edit: TextEdit) {}
    func replace(_ range: NSRange, with replacement: String) {}
    func load(_ text: String) { self.text = text }
    func reveal(_ range: NSRange) {}
}

@MainActor @Suite struct EditorTextMenuTests {
    private static let deleteTasks = "Delete Completed and Cancelled Tasks…"

    private func make(_ text: String, caretAt caret: Int) -> (EditorSession, MenuBuffer) {
        let session = EditorSession(text: text)
        let buffer = MenuBuffer(text, caretAt: caret)
        session.attach(buffer)
        return (session, buffer)
    }

    /// The configuration of an app that offers its action on the note, disabled without a completed task.
    private func configuration(completedTasks: Int, isPlainText: Bool = false) -> EditorConfiguration {
        EditorConfiguration(
            contextMenu: {
                EditorContextMenu(
                    title: "", items: [],
                    noteItems: [EditorMenuItem(title: Self.deleteTasks, isEnabled: completedTasks > 0) {}])
            }, isPlainText: isPlainText)
    }

    private var tableTitles: [String] {
        TableRowAction.allCases.map(EditorTableMenu.title) + TableColumnAction.allCases.map(EditorTableMenu.title)
    }

    @Test func inATableTheRowsAndColumnsComeBeforeTheActionsOnTheNote() {
        let (session, buffer) = make(table, caretAt: (table as NSString).range(of: "1").location)
        let groups = EditorTextMenu.groups(
            for: session, configuration: configuration(completedTasks: 1), isEditable: true)
        #expect(groups.map { $0.map(\.title) } == [tableTitles, [Self.deleteTasks]])
        #expect(groups.last?.first?.isEnabled == true)
        withExtendedLifetime(buffer) {}
    }

    @Test func outsideATableThereAreNoItemsOfATable() {
        let (session, buffer) = make("text\n\n" + table, caretAt: 1)
        let groups = EditorTextMenu.groups(
            for: session, configuration: configuration(completedTasks: 1), isEditable: true)
        #expect(groups.map { $0.map(\.title) } == [[Self.deleteTasks]])
        withExtendedLifetime(buffer) {}
    }

    @Test func aReadOnlyNoteIsOfferedNothing() {
        let (session, buffer) = make(table, caretAt: 2)
        let groups = EditorTextMenu.groups(
            for: session, configuration: configuration(completedTasks: 1), isEditable: false)
        #expect(groups.isEmpty)
        withExtendedLifetime(buffer) {}
    }

    @Test func withoutACompletedTaskTheActionIsDisabledAsOnTheMac() {
        let (session, buffer) = make("- [ ] a\n", caretAt: 1)
        let groups = EditorTextMenu.groups(
            for: session, configuration: configuration(completedTasks: 0), isEditable: true)
        #expect(groups.map { $0.map(\.isEnabled) } == [[false]])
        withExtendedLifetime(buffer) {}
    }

    @Test func plainTextHasNoTableAndAnAppWithoutActionsAddsNothing() {
        let (session, buffer) = make(table, caretAt: 2)
        #expect(
            EditorTextMenu.groups(
                for: session, configuration: EditorConfiguration(isPlainText: true), isEditable: true
            ).isEmpty)
        withExtendedLifetime(buffer) {}
    }

    @Test func aTableActionIsOneEdit() throws {
        let (session, buffer) = make(table, caretAt: (table as NSString).range(of: "1").location)
        let groups = EditorTextMenu.groups(for: session, configuration: EditorConfiguration(), isEditable: true)
        let insert = try #require(
            groups.first?.first { $0.title == EditorTableMenu.title(of: TableRowAction.insertBelow) })
        insert.action()
        #expect(buffer.commands.count == 1)
    }

    #if canImport(AppKit)
    @Test func oneUndoTakesATableActionBack() throws {
        let session = EditorSession(text: table)
        let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        controller.textView.setSelectedRange(NSRange(location: (table as NSString).range(of: "1").location, length: 0))
        // The window is never shown: it only gives the text view its undo manager.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        defer { window.contentView = nil }
        let manager = try #require(controller.textView.undoManager)
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        let groups = EditorTextMenu.groups(for: session, configuration: EditorConfiguration(), isEditable: true)
        let insert = try #require(
            groups.first?.first { $0.title == EditorTableMenu.title(of: TableRowAction.insertBelow) })
        insert.action()
        manager.endUndoGrouping()
        #expect(controller.textView.string != table)
        manager.undo()
        #expect(controller.textView.string == table)
        #expect(!manager.canUndo)
    }
    #endif
}
#endif
