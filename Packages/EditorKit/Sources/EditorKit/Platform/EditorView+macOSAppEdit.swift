#if canImport(AppKit)
import AppKit

extension EditorController {
    /// AppKit does not always send `textDidChange` for an undo or redo, so the session would not learn that the text
    /// changed, nor that undo made it (the save must not repair it then, ``EditorSession/repairForSave()``). An edit of
    /// the characters made while undoing is noted (``noteUndoEdit()``) and reported when the undo manager finishes it.
    func observeUndo() {
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(undoManagerDidUndoOrRedo(_:)), name: name, object: nil)
        }
    }

    /// The characters changed (the text storage finished an edit): notes it when undo or redo made it.
    func noteUndoEdit() {
        guard !isProgrammatic, let manager = textView.undoManager, manager.isUndoing || manager.isRedoing else {
            return
        }
        undoEditPending = true
    }

    @objc private func undoManagerDidUndoOrRedo(_ notification: Notification) {
        guard undoEditPending, notification.object as AnyObject? === textView.undoManager else { return }
        undoEditPending = false
        core.session.userDidEdit(undoing: true)
        scheduleLinkDecoration()
    }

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
