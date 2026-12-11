import Foundation

/// What was pasted or dropped into the editor besides text.
public enum EditorAttachment: Sendable, Equatable {
    /// Files (from Finder): they are copied into the vault, the originals stay where they are.
    case files([URL])
    /// An image from the pasteboard with the extension of its format (`png`).
    case image(Data, fileExtension: String)
}

extension EditorSession {
    /// True when the app takes pasted and dropped attachments.
    public var acceptsAttachments: Bool { attachmentProvider != nil }

    /// The edit that inserts the link of `attachment` over `range` (the selection of a paste, an empty range at
    /// the drop position), with the caret after the link. `nil` when no provider is set or it declined.
    public func attachmentEdit(for attachment: EditorAttachment, replacing range: NSRange) -> TextEdit? {
        guard let text = attachmentProvider?(attachment), !text.isEmpty else { return nil }
        let end = range.location + (text as NSString).length
        return TextEdit(range: range, replacement: text, selection: NSRange(location: end, length: 0))
    }
}
