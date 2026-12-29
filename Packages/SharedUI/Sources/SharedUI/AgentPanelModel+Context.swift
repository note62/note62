import AgentKit
import Foundation

extension AgentPanelModel {
    /// The note and the selection the next message carries, as the chips show them: only what the agent may see
    /// (a locked or excluded note is not attached, so it has no chip) and what the user did not take off.
    public var attachedContext: AgentContext {
        let access = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders)
        var attached = AgentContext()
        // Read from the source, not from the copy the view polls: the copy is only as fresh as the last poll (the
        // loop does not run while the panel is hidden), and what the next message carries must be what is open now.
        _ = context
        let current = contextSource()
        if let note = current.note, access.canUse(note), !isDismissed(current) { attached.currentNote = note }
        if let selection = current.selection, selection != dismissedSelection {
            if !selection.text.isEmpty && access.canUse(selection.path) { attached.selection = selection }
        }
        attached.images = imageAttachments
        attached.files = fileAttachments
        return attached
    }

    /// A note is open but the agent may not have it (locked or in an excluded folder), so there is no chip for it.
    public var openNoteIsOffLimits: Bool {
        guard let note = contextSource().note else { return false }
        return !AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders).canUse(note)
    }

    /// Reads the open note and its selection (the view calls it a few times a second: the editor does not report
    /// a changed selection).
    /// What ``refreshContext()`` would read now. A view that observes it knows when to call it.
    public var currentContext: AgentComposerContext { contextSource() }

    public func refreshContext() {
        let fresh = contextSource()
        // A dismissal lasts until the note (or the selection) changes: coming back to the same note or selecting
        // the same text again attaches it again.
        if !isDismissed(fresh) {
            dismissedNote = nil
            dismissedNoteToken = nil
        }
        if fresh.selection != dismissedSelection { dismissedSelection = nil }
        if fresh != context { context = fresh }
    }

    public func dismissNoteChip() {
        let current = contextSource()
        dismissedNote = current.note
        dismissedNoteToken = current.noteToken
    }

    /// The person took the chip of this very note off (the same path in the same editor).
    func isDismissed(_ current: AgentComposerContext) -> Bool {
        current.note != nil && current.note == dismissedNote && current.noteToken == dismissedNoteToken
    }

    /// Takes off the selection that is shown now: the polled copy may still hold the previous one.
    public func dismissSelectionChip() { dismissedSelection = contextSource().selection }
}
