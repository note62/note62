import AppKit
import SwiftUI

/// The text field of a view definition: monospaced, and without the substitutions of the system that would damage
/// it (smart quotes and dashes turn `"` and `-` into characters the parser does not know).
struct DefinitionTextEditor: NSViewRepresentable {
    @Binding var text: String
    var textColor: Color
    var accessibilityLabel: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textContainerInset = NSSize(width: 4, height: 4)
        view.setAccessibilityLabel(accessibilityLabel)
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        if coordinator.appliedColor != textColor {
            coordinator.appliedColor = textColor
            view.textColor = NSColor(textColor)
            view.insertionPointColor = NSColor(textColor)
        }
        // Not while an input method composes text: replacing it would end the composition.
        guard !view.hasMarkedText() else { return }
        // Byte by byte: `!=` takes a text and its other Unicode normalization for the same.
        guard !view.string.utf8.elementsEqual(text.utf8) else { return }
        // The text was changed from outside (the controls). It goes in as an edit of the text view, so that it is
        // a step of undo and the undo stack does not keep ranges of the text that is gone.
        let selection = view.selectedRange()
        let whole = NSRange(location: 0, length: (view.string as NSString).length)
        coordinator.isReplacing = true
        defer { coordinator.isReplacing = false }
        if view.shouldChangeText(in: whole, replacementString: text) {
            view.textStorage?.replaceCharacters(in: whole, with: text)
            view.didChangeText()
        }
        view.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DefinitionTextEditor
        var appliedColor: Color?
        /// The text is being replaced from outside: the change is not the user's typing and is not sent back.
        var isReplacing = false

        init(_ parent: DefinitionTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard !isReplacing, let view = notification.object as? NSTextView else { return }
            if !parent.text.utf8.elementsEqual(view.string.utf8) { parent.text = view.string }
        }
    }
}
