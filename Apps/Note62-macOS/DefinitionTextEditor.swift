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
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        view.textColor = NSColor(textColor)
        view.insertionPointColor = NSColor(textColor)
        // Only when the text was changed from outside (the controls): setting it moves the insertion point.
        if view.string != text {
            let range = view.selectedRange()
            view.string = text
            view.setSelectedRange(NSRange(location: min(range.location, (text as NSString).length), length: 0))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DefinitionTextEditor

        init(_ parent: DefinitionTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            if parent.text != view.string { parent.text = view.string }
        }
    }
}
