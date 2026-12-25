#if canImport(AppKit)
import AppKit

extension EditorController {
    /// "Make Badge" of the context menu with its seven colors (docs/03): only over a selection of one line that
    /// "Insert Badge" can wrap, in a Markdown note, outside code, comments and links.
    func badgeMenu() -> EditorContextMenu? {
        let selection = textView.selectedRange()
        guard !isPlainText, textView.isEditable, !textView.hasMarkedText(),
            BadgeCommands.canWrap(in: textView.string as NSString, selection: selection)
        else { return nil }
        let kind = core.highlight.lineKind(at: selection.location)
        guard kind == .plain || kind == .table, !core.highlight.excludesBadge(in: selection) else { return nil }
        let items = BadgeColor.allCases.map { color in
            EditorMenuItem(
                title: Bundle.module.localizedString(forKey: "badge.\(color.rawValue)", value: nil, table: nil)
            ) { [weak self] in
                self?.core.session.makeBadge(color: color)
            }
        }
        return EditorContextMenu(title: String(localized: "badge.make", bundle: .module), items: items)
    }
}
#endif
