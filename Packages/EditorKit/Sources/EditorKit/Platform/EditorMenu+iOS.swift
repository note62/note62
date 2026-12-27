#if canImport(UIKit) && !canImport(AppKit)
import UIKit

extension EditorController {
    /// The menu of the text (a selection, a long press, a secondary click with a pointer): the items of the system
    /// stay, the editor adds its own after them. The selector is spelled out: UIKit would not notice a typo in an
    /// optional method of the delegate.
    @objc(textView:editMenuForTextInRanges:suggestedActions:)
    func textView(
        _ textView: UITextView, editMenuForTextInRanges ranges: [NSValue], suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        let groups = EditorTextMenu.groups(
            for: core.session, configuration: core.configuration,
            isEditable: textView.isEditable && textView.markedTextRange == nil)
        var added = groups.map { group in
            UIMenu(options: .displayInline, children: group.map(Self.action))
        }
        // Also in a read-only note and while writing, where a tap on a link places the caret.
        if let link = selectedLink() {
            let open = UIAction(title: String(localized: "link.open", bundle: .module)) { [weak self] _ in
                self?.core.session.open(link)
            }
            added.insert(UIMenu(options: .displayInline, children: [open]), at: 0)
        }
        if let tag = selectedTag() {
            let show = UIAction(title: String(localized: "tag.show", bundle: .module)) { [weak self] _ in
                self?.core.session.open(tag)
            }
            added.insert(UIMenu(options: .displayInline, children: [show]), at: 0)
        }
        // `nil` is the menu of the system.
        guard !added.isEmpty else { return nil }
        return UIMenu(children: suggestedActions + added)
    }

    private static func action(_ item: EditorMenuItem) -> UIAction {
        UIAction(title: item.title, attributes: item.isEnabled ? [] : .disabled) { _ in item.action() }
    }
}
#endif
