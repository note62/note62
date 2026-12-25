#if canImport(AppKit) || canImport(UIKit)
import Foundation

// What the editor offers at the caret (docs/03), decided once for the Mac and iOS; the platforms only show it.

/// What typing at the caret opens.
enum TypingCompletion: Equatable {
    case none
    /// A `@` that starts a date: the date picker (Mac) or "Pick Date" in the bar (iOS), never a list.
    case date(DatePickContext)
    case list(LinkCompletionContext, [LinkSuggestion])
    /// A list that is computed off the main thread and shown when it is ready.
    case deferred(PendingSuggestions)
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
        if let pending = deferredSuggestions(at: selection.location) { return .deferred(pending) }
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

    private func deferredSuggestions(at caret: Int) -> PendingSuggestions? {
        guard let context = session.completionContext(at: caret), context.stage == .note else { return nil }
        return session.deferredSuggestionProvider?(context).map { PendingSuggestions(context: context, job: $0) }
    }

    /// Whether the answer for `pending` is still about what is at the caret; an outdated one is not shown.
    func isCurrent(_ pending: PendingSuggestions, at selection: NSRange, isEditable: Bool, isComposing: Bool) -> Bool {
        selection.length == 0 && isEditable && !isComposing
            && session.completionContext(at: selection.location) == pending.context
    }
}
#endif
