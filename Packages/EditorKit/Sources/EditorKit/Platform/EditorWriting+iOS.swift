#if canImport(UIKit) && !canImport(AppKit)
import UIKit

/// The keyboard of a note that opens to be written in (docs/09).
extension EditorController {
    func beginWriting(at location: Int) {
        let length = (textView.text as NSString).length
        reveal(NSRange(location: min(max(location, 0), length), length: 0))
        // Only on the iPhone (docs/09); the iPad stays as it is.
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        giveKeyboard(attempts: 20)
    }

    /// The view may not be in a window yet, or still be under the preview, when the note has just opened: it asks
    /// again a moment later, a few times. A note that is only read takes no keyboard.
    private func giveKeyboard(attempts: Int) {
        if textView.window != nil, textView.isEditable, !core.configuration.isHidden {
            textView.becomeFirstResponder()
            return
        }
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
            self?.giveKeyboard(attempts: attempts - 1)
        }
    }
}
#endif
