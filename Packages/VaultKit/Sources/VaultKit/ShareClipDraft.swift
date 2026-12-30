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
    /// The shared text, when there is no address.
    public var text: String?
    /// The article of the page as Markdown; `nil`: the page has none.
    public var article: String?
    /// The choice Whole article / Link only; without an article it does nothing.
    public var savesArticle = true
    public var comment: String
    /// The chosen place; `nil`: by what is shared.
    public var place: ShareClipPlace?
    /// The vault of the list the place was chosen from.
    public var vault: UUID?

    public init(
        url: String = "", title: String = "", tagsText: String = "", selection: String? = nil, text: String? = nil,
        article: String? = nil, comment: String = "", place: ShareClipPlace? = nil, vault: UUID? = nil
    ) {
        self.url = url
        self.title = title
        self.tagsText = tagsText
        self.selection = selection
        self.text = text
        self.article = article
        self.comment = comment
        self.place = place
        self.vault = vault
    }

    /// The tags of ``tagsText``: split at spaces and commas, not yet normalized (``WebClipNote`` does that).
    public var tags: [String] {
        tagsText.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    /// The record for the mailbox. The title and the comment are trimmed; a blank selection, text or comment
    /// becomes `nil`.
    public func clip(captured: Date) -> ShareClip {
        func kept(_ value: String?) -> String? {
            value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? value : nil
        }
        return ShareClip(
            url: url, title: title.trimmingCharacters(in: .whitespacesAndNewlines), tags: tags,
            selection: kept(selection), text: kept(text), article: savesArticle ? kept(article) : nil,
            comment: kept(comment.trimmingCharacters(in: .whitespacesAndNewlines)), place: place,
            // The vault matters for a chosen folder only.
            vault: place.map { if case .folder = $0 { vault } else { nil } } ?? nil, captured: captured)
    }
}
