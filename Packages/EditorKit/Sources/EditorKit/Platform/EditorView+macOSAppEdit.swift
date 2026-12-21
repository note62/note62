#if canImport(AppKit)
import AppKit

extension EditorController {
    /// An edit the app makes on its own (a task changed from the preview). The editor that is only covered by the
    /// preview is read-only just to keep the keys out (`EditorConfiguration.isHidden`): such an edit lifts that for
    /// its own duration so that `shouldChangeText` accepts it. A note that is read-only for real stays untouched.
    func applyAppEdit(_ edit: TextEdit) {
        let lift = !textView.isEditable && core.configuration.isHidden
        if lift { textView.isEditable = true }
        defer { if lift { textView.isEditable = false } }
        // A step of undo of its own: not merged with the typing before or after it.
        textView.breakUndoCoalescing()
        applyUserEdit(edit)
        textView.breakUndoCoalescing()
    }
}
#endif
