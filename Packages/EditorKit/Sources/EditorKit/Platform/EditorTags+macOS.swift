#if canImport(AppKit)
import AppKit

// The pointer of the editor, and what it and VoiceOver say over a tag (docs/03, "Tags in the text").

extension EditorTextView {
    // MARK: Cursor

    override func resetCursorRects() {
        super.resetCursorRects()
        for case let panel as any EditorFloatingPanel in subviews where !panel.isHidden {
            addCursorRect(panel.frame, cursor: .arrow)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if !setPanelCursor(for: event), !setTagCursor(at: event.locationInWindow, flags: event.modifierFlags) {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        if !setPanelCursor(for: event), !setTagCursor(at: event.locationInWindow, flags: event.modifierFlags) {
            super.mouseMoved(with: event)
        }
    }

    /// ⌘ pressed or released while the pointer rests on a tag.
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        let location = window.mouseLocationOutsideOfEventStream
        let point = convert(location, from: nil)
        guard visibleRect.contains(point), tagProbe?(characterIndexForInsertion(at: point)) != nil else { return }
        if !setTagCursor(at: location, flags: event.modifierFlags) { NSCursor.iBeam.set() }
    }

    /// The pointing hand where a click opens a tag now: with ⌘ or ⌥ held, as `mouseDown` reads it. A plain click
    /// only places the caret, so the pointer stays the one of text then.
    private func setTagCursor(at location: NSPoint, flags: NSEvent.ModifierFlags) -> Bool {
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) || flags == .option,
            tagProbe?(characterIndexForInsertion(at: convert(location, from: nil))) != nil
        else { return false }
        NSCursor.pointingHand.set()
        return true
    }

    // MARK: VoiceOver

    /// VoiceOver reads the note as one element: its action opens the tag at the caret.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let others = super.accessibilityCustomActions() ?? []
        guard let tag = tagProbe?(selectedRange().location) else { return others.isEmpty ? nil : others }
        let name = String(localized: "tag.show", bundle: .module)
        let show = NSAccessibilityCustomAction(name: name) { [weak self] in
            self?.openTag?(tag)
            return true
        }
        return others + [show]
    }
}
#endif
