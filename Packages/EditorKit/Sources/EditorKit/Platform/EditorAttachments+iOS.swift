#if canImport(UIKit) && !canImport(AppKit)
import UIKit

// Pasting and dropping attachments on iOS (docs/05).

extension EditorTextView {
    /// Whether "Paste" is offered for an attachment. Only the types are asked for: reading the items would count
    /// as reading the pasteboard.
    var offersAttachmentPaste: Bool {
        let pasteboard = UIPasteboard.general
        guard isEditable, attachmentPaste() != nil, let items = pasteboard.types(forItemSet: nil) else { return false }
        let hasText = pasteboard.hasStrings
        return items.contains { AttachmentTypes.isAttachment($0, hasName: false, hasText: hasText) }
    }

    /// The items of the pasteboard that become attachments.
    func pastedAttachments() -> [NSItemProvider] {
        guard isEditable, attachmentPaste() != nil else { return [] }
        return AttachmentTypes.attachments(in: .general)
    }
}

extension EditorController: UITextDropDelegate {
    private func droppedAttachments(_ drop: UITextDropRequest) -> [NSItemProvider] {
        // A drag inside the text view moves text.
        guard textView.isEditable, !drop.isSameView, core.session.attachmentItemHandler != nil else { return [] }
        return AttachmentTypes.attachments(in: drop.dropSession.items.map(\.itemProvider))
    }

    func textDroppableView(
        _ textDroppableView: UIView & UITextDroppable, proposalForDrop drop: UITextDropRequest
    ) -> UITextDropProposal {
        guard !droppedAttachments(drop).isEmpty else { return drop.suggestedProposal }
        let proposal = UITextDropProposal(operation: .copy)
        proposal.dropPerformer = .delegate
        return proposal
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable, willPerformDrop drop: UITextDropRequest) {
        let items = droppedAttachments(drop)
        guard !items.isEmpty else { return }
        // The links go to the caret when the files are loaded: the caret goes to where they were dropped.
        let offset = textView.offset(from: textView.beginningOfDocument, to: drop.dropPosition)
        textView.selectedRange = NSRange(location: offset, length: 0)
        core.session.attachmentItemHandler?(items, true)
    }
}
#endif
