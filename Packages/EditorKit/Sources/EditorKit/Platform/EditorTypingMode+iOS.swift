#if canImport(UIKit) && !canImport(AppKit)
import UIKit

/// Autocorrect and capitalization follow what is at the caret (`TypingMode`). Smart quotes, dashes and
/// insert/delete stay off everywhere (set once in `init`), they change Markdown.
extension EditorController {
    func applyTypingTraits() {
        let isProse = typingMode == .prose
        textView.autocorrectionType = isProse ? .default : .no
        textView.autocapitalizationType = isProse ? .sentences : .none
        textView.spellCheckingType = isProse ? .default : .no
        textView.inlinePredictionType = isProse ? .default : .no
    }

    /// Looks at the caret after the current keystroke is through: the keyboard must not be reloaded from inside
    /// the text input.
    func scheduleTypingMode() {
        guard !isTypingModeScheduled else { return }
        isTypingModeScheduled = true
        Task { [weak self] in
            self?.isTypingModeScheduled = false
            self?.updateTypingMode()
        }
    }

    /// The keyboard is reloaded only when the mode changes, never while a word is being composed.
    func updateTypingMode() {
        guard textView.markedTextRange == nil,
            let mode = core.highlight.settledTypingMode(at: textView.selectedRange), mode != typingMode
        else { return }
        typingMode = mode
        applyTypingTraits()
        if textView.isFirstResponder { textView.reloadInputViews() }
    }
}
#endif
