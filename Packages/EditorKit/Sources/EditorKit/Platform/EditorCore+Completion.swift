#if canImport(AppKit) || canImport(UIKit)
import Foundation

// What the editor offers at the caret (docs/03), decided once for the Mac and iOS; the platforms only show it.

/// What typing at the caret opens.
enum TypingCompletion: Equatable {
    case none
    /// A `@` that starts a date: the date picker (Mac) or "Pick Date" in the bar (iOS), never a list.
    case date(DatePickContext)
    case list(LinkCompletionContext, [LinkSuggestion])
}

extension EditorCore {
    /// Nothing is offered over a selection, in a read-only text, while a word is being composed, in code or in
    /// the frontmatter.
    func typingCompletion(at selection: NSRange, isEditable: Bool, isComposing: Bool) -> TypingCompletion {
        let isPlainText = configuration.isPlainText
        guard selection.length == 0, isEditable, !isComposing, !isPlainText || configuration.isCSV else {
            return .none
        }
        let kind = highlight.lineKind(at: selection.location)
        // In a table only a badge is offered (the cells are where states are marked).
        let isBadgeInTable = kind == .table && session.completionContext(at: selection.location)?.stage == .badge
        guard kind == .plain || isBadgeInTable else { return .none }
        let mayBeDate = !isPlainText && !isBadgeInTable
        if mayBeDate, let context = session.dateContext(at: selection.location, typingOnly: true) {
            return .date(context)
        }
        guard let found = session.suggestions(at: selection.location) else { return .none }
        // A `/` in a comment or in inline code is only a slash: Return and Tab keep their usual meaning there.
        if found.context.stage == .slash, highlight.isInCommentOrInlineCode(before: selection.location) {
            return .none
        }
        // The brackets may be a link, a callout marker or a checkbox, and code or a comment takes no badge.
        let bracket = NSRange(location: found.context.range.location - 2, length: 1)
        if found.context.stage == .badge, highlight.excludesBadge(in: bracket) { return .none }
        return .list(found.context, found.suggestions)
    }
}
#endif
