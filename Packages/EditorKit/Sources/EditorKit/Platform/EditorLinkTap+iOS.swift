#if canImport(UIKit) && !canImport(AppKit)
import UIKit

// A tap on a link (docs/03, "Tapping in the editor"). The rules are `LinkTap`; this knows the glyphs.

extension EditorController {
    /// Like the checkbox tap: while it takes a touch, the recognizers of the text view do not begin, so the editor
    /// does not take the keyboard.
    func installLinkTap() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedLink(_:)))
        tap.delegate = self
        textView.linkTap = tap
        textView.opensLink = { [weak self] point, modifiers in
            self?.tapTarget(at: point, modifiers: modifiers) != nil
        }
        textView.addGestureRecognizer(tap)
    }

    @objc private func tappedLink(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended,
            let target = tapTarget(at: gesture.location(in: textView), modifiers: gesture.modifierFlags)
        else { return }
        hideCompletion()
        switch target {
        case .link(let link): core.session.open(link)
        case .tag(let tag): core.session.open(tag)
        }
    }

    /// What a tap at `point` opens now: a link, or a tag by the same rules.
    private func tapTarget(at point: CGPoint, modifiers: UIKeyModifierFlags) -> TapTarget? {
        let opens = LinkTap.opens(
            isWriting: textView.isFirstResponder, isEditable: textView.isEditable,
            command: modifiers.contains(.command))
        guard opens, textView.markedTextRange == nil, let index = hitIndex(at: point) else { return nil }
        if let link = LinkTap.link(at: index, in: links()) {
            return core.session.canOpen(link) ? .link(link) : nil
        }
        return core.session.tag(under: index).map(TapTarget.tag)
    }

    /// The links of the text, read again only when it changed: every touch asks.
    func links() -> [EditorLink] {
        guard !core.configuration.isPlainText else { return [] }
        let text = textView.textStorage.string
        if let linkCache, linkCache.text == text { return linkCache.links }
        let links = EditorLinks.links(in: text)
        linkCache = (text, links)
        return links
    }

    /// The link at the start of the selection, for the menu of the text and the action of VoiceOver.
    func selectedLink() -> EditorLink? {
        let link = EditorLinks.link(at: textView.selectedRange.location, in: links())
        return link.flatMap { core.session.canOpen($0) ? $0 : nil }
    }

    /// The tag at the start of the selection, for the menu of the text and the action of VoiceOver.
    func selectedTag() -> TextTag? {
        core.session.tag(atInsertionPoint: textView.selectedRange.location)
    }
}

private enum TapTarget {
    case link(EditorLink)
    case tag(TextTag)
}
#endif
