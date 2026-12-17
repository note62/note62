import AppKit
import SharedUI
import SwiftUI

/// Gives the search field of a floating panel the keyboard and lets Esc close the panel (#677).
///
/// `@FocusState` set in `onAppear` is not enough: the panel appears with a transition while the editor
/// (an `NSTextView`) holds the first responder, and SwiftUI's request can come before the `NSTextField` is in
/// the window, so the field stays without the keyboard until a click. Esc then goes to the editor and never
/// reaches the panel. This view sits behind the field, takes the keyboard for it at the AppKit level (with a few
/// retries) and watches Esc in its window for as long as the panel is on screen.
struct PaletteKeyboardView: NSViewRepresentable {
    let onEscape: () -> Void

    func makeNSView(context: Context) -> PaletteKeyboardNSView {
        let view = PaletteKeyboardNSView()
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ view: PaletteKeyboardNSView, context: Context) {
        view.onEscape = onEscape
    }

    static func dismantleNSView(_ view: PaletteKeyboardNSView, coordinator: ()) {
        view.stop()
    }
}

final class PaletteKeyboardNSView: NSView {
    var onEscape: () -> Void = {}
    private var monitor: Any?
    private var focusTask: Task<Void, Never>?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        if window != nil { start() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func stop() {
        focusTask?.cancel()
        focusTask = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === window, event.keyCode == 53,
                event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
            else { return event }
            let composing = (window?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
            guard PaletteKeyboard.escapeClosesPanel(isComposingText: composing) else { return event }
            onEscape()
            return nil
        }
        focusTask = Task { @MainActor [weak self] in
            var attempt = 0
            while !Task.isCancelled, let self {
                if focusField() || !PaletteKeyboard.needsAnotherTry(fieldHasKeyboard: false, attempt: attempt) {
                    break
                }
                try? await Task.sleep(for: .milliseconds(PaletteKeyboard.focusRetryDelays[attempt]))
                attempt += 1
            }
        }
    }

    /// Makes the text field behind this view the first responder; `true` when it has the keyboard.
    @MainActor private func focusField() -> Bool {
        guard let window, let content = window.contentView else { return false }
        let mine = convert(bounds, to: nil)
        var best: (field: NSTextField, area: CGFloat)?
        collectFields(in: content) { field in
            let rect = field.convert(field.bounds, to: nil).intersection(mine)
            guard !rect.isNull else { return }
            let area = rect.width * rect.height
            if area > (best?.area ?? 0) { best = (field, area) }
        }
        guard let field = best?.field else { return false }
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.delegate === field {
            return true
        }
        window.makeFirstResponder(field)
        guard let editor = window.firstResponder as? NSTextView else { return false }
        return editor.isFieldEditor && editor.delegate === field
    }

    private func collectFields(in view: NSView, _ visit: (NSTextField) -> Void) {
        if let field = view as? NSTextField, field.isEditable, !field.isHiddenOrHasHiddenAncestor { visit(field) }
        for child in view.subviews { collectFields(in: child, visit) }
    }
}
