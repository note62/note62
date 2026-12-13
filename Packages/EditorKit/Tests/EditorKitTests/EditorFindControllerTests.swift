#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

@MainActor private var openWindows: [NSWindow] = []

@MainActor
private func makeController(_ text: String) -> (EditorController, EditorSession) {
    let session = EditorSession(text: text, clock: ManualClock())
    let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
    // The undo manager is the one of the window.
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
        defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = controller.scrollView
    openWindows.append(window)
    // No run loop here: the steps of undo are cut by hand, like the events of the user cut them.
    controller.textView.undoManager?.groupsByEvent = false
    controller.textView.undoManager?.beginUndoGrouping()
    return (controller, session)
}

@MainActor
private func undo(_ controller: EditorController) {
    controller.textView.undoManager?.endUndoGrouping()
    controller.textView.undoManager?.undo()
    controller.textView.undoManager?.beginUndoGrouping()
}

@MainActor
private func backgrounds(of controller: EditorController) -> [NSRange] {
    guard let manager = controller.textView.textLayoutManager, let content = manager.textContentManager else {
        return []
    }
    var found: [NSRange] = []
    manager.enumerateRenderingAttributes(from: manager.documentRange.location, reverse: false) { _, attributes, range in
        if attributes[.backgroundColor] != nil {
            let start = content.offset(from: content.documentRange.location, to: range.location)
            found.append(NSRange(location: start, length: content.offset(from: range.location, to: range.endLocation)))
        }
        return true
    }
    return found
}

@MainActor @Suite struct EditorFindControllerTests {
    @Test func replaceAllIsOneStepOfUndoAndTheSessionLearnsAboutIt() {
        let (controller, session) = makeController("a-a-a")
        session.find.open(replace: true)
        session.find.query = "a"
        session.find.replacement = "xy"
        session.find.replaceAll()
        #expect(controller.textView.string == "xy-xy-xy")
        #expect(session.isDirty)
        undo(controller)
        #expect(controller.textView.string == "a-a-a")
    }

    @Test func replaceCurrentIsOneStepOfUndo() {
        let (controller, session) = makeController("a-a")
        session.find.open(replace: true)
        session.find.query = "a"
        session.find.replacement = "b"
        session.find.replaceCurrent()
        #expect(controller.textView.string == "b-a")
        undo(controller)
        #expect(controller.textView.string == "a-a")
    }

    @Test func theMatchesAreMarkedWithoutTouchingTheText() {
        let (controller, session) = makeController("one two one")
        session.find.open()
        session.find.query = "one"
        #expect(!backgrounds(of: controller).isEmpty)
        #expect(controller.textView.string == "one two one")
        #expect(!session.isDirty)
        session.find.close()
        #expect(backgrounds(of: controller).isEmpty)
    }

    @Test func aReadOnlyEditorDoesNotReplace() {
        let (controller, session) = makeController("a a")
        controller.update(configuration: EditorConfiguration(isEditable: false), appearance: .light)
        #expect(!session.find.canReplace)
        session.find.open(replace: true)
        session.find.query = "a"
        session.find.replacement = "b"
        session.find.replaceAll()
        #expect(controller.textView.string == "a a")
        #expect(session.find.matches.count == 2)
    }

    @Test func closingTheBarFocusesTheTextView() {
        let (controller, session) = makeController("a")
        session.find.open()
        session.find.close()
        #expect(controller.textView.window?.firstResponder === controller.textView)
    }

    @Test func escapeInTheTextClosesTheBar() {
        let (controller, session) = makeController("a")
        let escape = #selector(NSResponder.cancelOperation(_:))
        #expect(!controller.textView(controller.textView, doCommandBy: escape))
        session.find.open()
        #expect(controller.textView(controller.textView, doCommandBy: escape))
        #expect(!session.find.isVisible)
        #expect(!controller.textView(controller.textView, doCommandBy: escape))
    }
}
#endif
