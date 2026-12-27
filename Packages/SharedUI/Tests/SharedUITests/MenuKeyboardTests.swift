#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import SharedUI

private final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct Fields: View {
    let request: Int?
    @State private var task = ""
    @State private var other = ""

    var body: some View {
        VStack {
            TextField("Other", text: $other)
            TextField("Task", text: $task).background(TextFieldKeyboard(request: request))
        }
        .padding()
    }
}

/// A panel like the one under the menu bar icon, never ordered in: nothing is shown and no keyboard is taken.
@MainActor
private struct Desk {
    let panel: Panel
    let host: NSHostingController<Fields>

    init(request: Int?) {
        host = NSHostingController(rootView: Fields(request: request))
        host.sizingOptions = []
        panel = Panel(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 300, height: 100),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentViewController = host
        panel.setContentSize(NSSize(width: 300, height: 100))
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    /// The text fields from the top: the other one, the one of the task.
    var fields: [NSTextField] {
        func find(_ view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return view.subviews.flatMap(find)
        }
        return find(host.view).sorted {
            $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY
        }
    }

    func has(_ field: Int) -> Bool { fields[field].currentEditor() != nil }
}

@MainActor
@Suite(.serialized) struct MenuKeyboardTests {
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(1300))
    }

    @Test func aRequestThatIsLostIsMadeAgain() async throws {
        let desk = Desk(request: 0)
        #expect(await eventually { desk.has(1) })
        // What happens to a request made while the window is not ready: the caret is nowhere.
        desk.panel.makeFirstResponder(nil)
        #expect(await eventually { desk.has(1) })
    }

    @Test func aClickIntoAnotherFieldIsNotTakenBack() async throws {
        let desk = Desk(request: 0)
        #expect(await eventually { desk.has(1) })
        desk.panel.makeFirstResponder(desk.fields[0])
        try await settle()
        #expect(desk.has(0))
    }

    @Test func aNewRequestMovesTheCaretFromAnotherField() async throws {
        let desk = Desk(request: nil)
        desk.panel.makeFirstResponder(desk.fields[0])
        try await settle()
        #expect(desk.has(0))
        desk.host.rootView = Fields(request: 1)
        #expect(await eventually { desk.has(1) })
    }

    @Test func withoutARequestTheCaretStaysAway() async throws {
        let desk = Desk(request: nil)
        try await settle()
        #expect(!desk.has(0) && !desk.has(1))
    }
}

/// The views of the window are in the app target, so how they ask is checked in their sources.
@Suite struct MenuKeyboardSourceTests {
    @Test(arguments: [
        ("QuickTaskView.swift", ".background(TextFieldKeyboard(request: focusRequest))"),
        ("MenuWindowSearch.swift", "KeyboardRequest()"),
    ])
    func theFieldsAskThroughTheSharedRequest(file: String, call: String) throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let source = try String(
            contentsOf: root.appendingPathComponent("Apps/Note62-macOS/" + file), encoding: .utf8)
        #expect(source.contains(call))
    }
}
#endif
