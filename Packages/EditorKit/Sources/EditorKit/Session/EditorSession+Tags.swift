import Foundation

// What a click or a tap on a tag needs of the session (docs/03, "Tags in the text").

extension EditorSession {
    /// The tags that can be opened now: none while there is nothing to search (``tagOpener``). Read again only
    /// when the text changed, because every touch and every move of the pointer asks.
    func openableTags() -> [TextTag] {
        guard tagOpener != nil else { return [] }
        let text = currentText
        // Byte for byte: `==` takes another normalization for the same text, and the ranges would be stale.
        if let textTagCache, textTagCache.text.utf8.elementsEqual(text.utf8) { return textTagCache.tags }
        let tags = EditorTags.tags(in: text)
        textTagCache = (text, tags)
        return tags
    }

    /// The tag that has the character at `index`.
    func tag(under index: Int) -> TextTag? {
        EditorTags.tag(under: index, in: openableTags())
    }

    /// The tag at the insertion point or the selection start `index`, for a click, the menu and VoiceOver.
    func tag(atInsertionPoint index: Int) -> TextTag? {
        EditorTags.tag(atInsertionPoint: index, in: openableTags())
    }

    /// Shows the notes with `tag`.
    func open(_ tag: TextTag) {
        tagOpener?(tag.name)
    }
}
