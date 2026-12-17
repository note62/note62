import EditorKit
import Foundation
import Testing

@testable import SharedUI

#if canImport(AppKit)
import AppKit
#endif

/// The jumps from the preview to the editor and what ⇧⌘C copies (docs/04, "Výběr a vstup do editace").
@MainActor
@Suite struct PreviewHostJumpTests {
    @Test func everyWayIntoTheEditorFromThePreviewIsAnExplicitJump() {
        let host = PreviewHost()
        var shown = 0
        host.showEditor = { shown += 1 }
        let preview = host.controller
        // "Edit Note" and "Edit Selection" change the mode as well; ⌘E must not land over them afterwards
        host.preview(preview, editLine: 4)
        #expect(shown == 1)
        #expect(host.takeExplicitJump())
        host.preview(preview, editLines: 1...2)
        #expect(host.takeExplicitJump())
        host.preview(preview, editAt: .init(line: 3))
        #expect(host.takeExplicitJump())
        // the mode change that follows is taken once
        #expect(!host.takeExplicitJump())
    }

    @Test func editNoteIsNotOverriddenByTheModeChangeItCauses() async throws {
        let host = PreviewHost()
        host.showEditor = {}
        let editor = EditorSession(text: "a\nb\n")
        let buffer = JumpRecordingBuffer()
        editor.attach(buffer)
        host.preview(host.controller, editLine: 1)
        host.land(from: .preview, to: .editor, editor: editor)
        try await Task.sleep(for: PreviewHost.landingDelay * 8)
        #expect(buffer.carets.isEmpty && buffer.scrolls.isEmpty)
    }

    #if canImport(AppKit)
    @Test func theSelectionOfThePreviewIsCopiedOnlyWhileItHasTheKeyboard() {
        let web = NSView()
        let inside = NSView()
        web.addSubview(inside)
        let editor = NSView()
        #expect(PreviewHost.isInside(web, web))
        #expect(PreviewHost.isInside(inside, web))
        #expect(!PreviewHost.isInside(editor, web))
        #expect(!PreviewHost.isInside(nil, web))
        // not in a window: nothing is on screen
        #expect(!PreviewHost.previewHasKeyboard(in: web))
    }

    @Test func theSelectionOfAHiddenPreviewIsNotCopied() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        let web = NSView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(web)
        defer { window.contentView = nil }
        web.isHidden = true
        #expect(!PreviewHost.previewHasKeyboard(in: web))
    }
    #endif
}

@MainActor
private final class JumpRecordingBuffer: EditorBuffer {
    var text = "a\nb\n"
    var carets: [Int] = []
    var scrolls: [Double] = []

    func replace(_ range: NSRange, with replacement: String) {}
    func load(_ text: String) {}
    func placeCaret(at location: Int) { carets.append(location) }
    func scroll(toTopLine line: Double) { scrolls.append(line) }
}
