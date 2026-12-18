import Foundation

/// What the window of the Share extension holds before the user presses Save (docs/10, "Sdílení do Note62"): the text
/// fields as typed. Pure, so the rules (tags, a blank selection) are tested without a window; ``clip(captured:)`` makes
/// the record that goes into the mailbox.
public struct ShareClipDraft: Equatable, Sendable {
    public var url: String
    public var title: String
    /// The tags field as typed: words separated by spaces or commas, a leading `#` is allowed.
    public var tagsText: String
    public var selection: String?

    public init(url: String, title: String = "", tagsText: String = "", selection: String? = nil) {
        self.url = url
        self.title = title
        self.tagsText = tagsText
        self.selection = selection
    }

    /// The tags of ``tagsText``: split at spaces and commas, not yet normalized (``WebClipNote`` does that).
    public var tags: [String] {
        tagsText.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    /// The record for the mailbox. The title is trimmed, a selection that is blank becomes `nil`.
    public func clip(captured: Date) -> ShareClip {
        let trimmed = selection?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ShareClip(
            url: url, title: title.trimmingCharacters(in: .whitespacesAndNewlines), tags: tags,
            selection: trimmed.isEmpty ? nil : selection, captured: captured)
    }
}
