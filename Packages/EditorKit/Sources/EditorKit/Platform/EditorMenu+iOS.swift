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
        // `nil` is the menu of the system.
        guard !groups.isEmpty else { return nil }
        let added = groups.map { group in
            UIMenu(options: .displayInline, children: group.map(Self.action))
        }
        return UIMenu(children: suggestedActions + added)
    }

    private static func action(_ item: EditorMenuItem) -> UIAction {
        UIAction(title: item.title, attributes: item.isEnabled ? [] : .disabled) { _ in item.action() }
    }
}
#endif
