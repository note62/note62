import Foundation

/// What the clipboard holds, in the terms the decision needs: the view reads the pasteboard once and passes this.
public struct ClipboardContents: Equatable, Sendable {
    /// The files on the clipboard (files copied in the Finder or by a screenshot tool), in any of the forms the
    /// system knows. Anything that is not a file URL is not here.
    public var fileURLs: [URL]
    /// The plain text, which a file copied from the Finder or a screenshot tool carries too (its path or name).
    public var text: String?
    /// The bytes of the best image on the clipboard (PNG and TIFF first), `nil` when there is none or none that
    /// can be read.
    public var imageData: Data?
    /// Whether the clipboard names an image type at all, readable or not.
    public var hasImageType: Bool

    public init(fileURLs: [URL] = [], text: String? = nil, imageData: Data? = nil, hasImageType: Bool = false) {
        self.fileURLs = fileURLs
        self.text = text
        self.imageData = imageData
        self.hasImageType = hasImageType || imageData != nil
    }
}

/// What ⌘V in the field of the message does (docs/08, "Přílohy ve zprávě"). Pure logic over `ClipboardContents`.
public enum ClipboardPasteAction: Equatable, Sendable {
    /// Files become attachments; the path in the text is not pasted.
    case attachFiles([URL])
    /// An image that exists only as data (a screenshot copied to the clipboard) becomes a PNG attachment.
    case attachImageData(Data)
    /// Text is pasted as before.
    case pasteText(String)
    /// An image type that cannot be read: said, not swallowed.
    case reportUnreadableImage
    /// An empty clipboard, or one with only types the field does not take: nothing happens.
    case nothing
}

public enum ClipboardPasteDecision {
    /// Files first (a screenshot tool puts a file, its image and its path as text on the clipboard at once), then
    /// image data. A clipboard that also holds text and no file pastes the text (a table copied from a
    /// spreadsheet carries a picture of it).
    public static func decide(_ contents: ClipboardContents) -> ClipboardPasteAction {
        let files = contents.fileURLs.filter(\.isFileURL)
        if !files.isEmpty { return .attachFiles(files) }
        if let text = contents.text, !text.isEmpty { return .pasteText(text) }
        if let data = contents.imageData, !data.isEmpty { return .attachImageData(data) }
        return contents.hasImageType ? .reportUnreadableImage : .nothing
    }
}
