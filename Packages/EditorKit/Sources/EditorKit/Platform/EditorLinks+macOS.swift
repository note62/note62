#if canImport(AppKit)
import AppKit
import MarkdownKit

// Suggestions for `[[` and the underline of links that point nowhere (docs/03).

extension EditorController {
    // MARK: Suggestions

    /// Looks at the caret after the edit has settled (the selection is where the typing left it).
    func scheduleCompletionCheck() {
        completionCheck?.cancel()
        pendingSuggestions = nil
        if suppressCompletion {
            suppressCompletion = false
            return
        }
        completionCheck = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            self?.refreshCompletion()
        }
    }

    private func refreshCompletion() {
        let selection = textView.selectedRange()
        let completionNow = core.typingCompletion(
            at: selection, isEditable: textView.isEditable, isComposing: textView.hasMarkedText())
        switch completionNow {
        case .none:
            hideCompletion()
            hideDate()
        case .date(let context):
            // A `@` that starts a date gets the date popover, not a list.
            hideCompletion()
            showDate(context, at: selection.location)
        case .list(let context, let suggestions):
            hideDate()
            showList(suggestions, context: context, at: selection.location)
        case .deferred(let pending):
            hideDate()
            // The list of this link stays until the new one is ready; a list of something else goes at once.
            if badgeSpan != nil || calloutSpan != nil || completion?.continues(in: pending.context) == false {
                hideCompletion()
            }
            pendingSuggestions = pending
            completionCheck = Task { @MainActor [weak self] in
                let found = await pending.answer()
                guard !Task.isCancelled else { return }
                self?.deliver(found, for: pending)
            }
        }
    }

    private func showList(_ suggestions: [LinkSuggestion], context: LinkCompletionContext, at caret: Int) {
        // The list of a callout or a badge is gone: Return and Tab belong to these suggestions now.
        let wasMenu = badgeSpan != nil || calloutSpan != nil
        badgeSpan = nil
        calloutSpan = nil
        completion = context
        show(suggestions, at: caret)
        // The menu had the current color selected; the suggestions start at the first row.
        if wasMenu { popup?.model.selected = 0 }
    }

    private func deliver(_ suggestions: [LinkSuggestion], for pending: PendingSuggestions) {
        pendingSuggestions = nil
        let selection = textView.selectedRange()
        guard
            core.isCurrent(
                pending, at: selection, isEditable: textView.isEditable, isComposing: textView.hasMarkedText())
        else { return }
        if suggestions.isEmpty {
            hideCompletion()
        } else {
            showList(suggestions, context: pending.context, at: selection.location)
        }
    }

    private func isStillAwaited(at caret: Int) -> Bool {
        guard let pending = pendingSuggestions, let now = core.session.completionContext(at: caret) else {
            return false
        }
        return pending.context.continues(in: now)
    }

    /// Computes the awaited list at once: a key that accepts a suggestion cannot wait for it.
    func finishPendingSuggestions() {
        guard let pending = pendingSuggestions else { return }
        completionCheck?.cancel()
        deliver(pending.job(), for: pending)
    }

    /// The caret moved: the list stays only while it is in the same `[[`.
    func validateCompletion() {
        let selection = textView.selectedRange()
        // The colors and icons of a callout stay while the caret is in its marker.
        if let span = calloutSpan {
            let now = selection.length == 0 ? core.session.calloutSpan(at: selection.location) : nil
            if let now, now.nameRange.location == span.nameRange.location {
                calloutSpan = now
            } else {
                hideCompletion()
            }
            return
        }
        // The colors of a badge stay while the caret is in that badge.
        if let span = badgeSpan {
            let now = selection.length == 0 ? core.session.badgeSpan(at: selection.location) : nil
            if let now, now.range.location == span.range.location { badgeSpan = now } else { hideCompletion() }
            return
        }
        // The first list of a link may still be computed: the caret moving inside it does not stop that.
        if popup == nil, selection.length == 0, isStillAwaited(at: selection.location) { return }
        guard let context = completion, selection.length == 0,
            let now = core.session.completionContext(at: selection.location), context.continues(in: now)
        else {
            hideCompletion()
            return
        }
        completion = now
    }

    fileprivate func show(_ suggestions: [LinkSuggestion], at caret: Int) {
        let view: CompletionPopupView
        if let existing = popup {
            view = existing
        } else {
            view = CompletionPopupView(frame: .zero)
            view.model.onAccept = { [weak self] index in self?.acceptSuggestion(at: index) }
            textView.addSubview(view)
            popup = view
        }
        view.model.corners = core.style.tokens.style.corners
        view.model.show(suggestions, keepingSelection: badgeSpan == nil && calloutSpan == nil)
        let height = view.height
        let width: CGFloat = 340
        var caretRect = NSRect(x: textView.textContainerInset.width, y: 0, width: 1, height: 16)
        if let window = textView.window {
            var actual = NSRange()
            let screen = textView.firstRect(
                forCharacterRange: NSRange(location: caret, length: 0), actualRange: &actual)
            caretRect = textView.convert(window.convertFromScreen(screen), from: nil)
        }
        let visible = textView.visibleRect
        var originY = caretRect.maxY + 2
        if originY + height > visible.maxY { originY = max(visible.minY, caretRect.minY - height - 2) }
        let originX = min(max(visible.minX + 8, caretRect.minX), max(visible.minX + 8, visible.maxX - width - 8))
        view.frame = NSRect(x: originX, y: originY, width: width, height: height)
    }

    func hideCompletion() {
        completionCheck?.cancel()
        pendingSuggestions = nil
        popup?.removeFromSuperview()
        popup = nil
        completion = nil
        badgeSpan = nil
        calloutSpan = nil
    }

    private func acceptSuggestion(at index: Int) {
        if let span = badgeSpan {
            acceptBadge(at: index, span: span)
            return
        }
        if let span = calloutSpan {
            acceptCalloutChoice(at: index, span: span)
            return
        }
        guard let view = popup, let context = completion, view.model.suggestions.indices.contains(index) else { return }
        let suggestion = view.model.suggestions[index]
        // The date popover and the suggestions of `[[` start from the text a command inserts: they have to be seen.
        let continues = suggestion.kind == .command && core.session.commandContinues(suggestion.insertText)
        hideCompletion()
        suppressCompletion = !continues
        core.session.accept(suggestion, in: context)
    }

    // MARK: Badges

    /// A click left the caret at `index`: in a badge the list of colors opens (and the badge can be removed).
    func showBadgeMenu(forClickAt index: Int) {
        guard !textView.hasMarkedText(), !isPlainText, core.highlight.lineKind(at: index) == .plain,
            core.session.badgeSpan(at: index) != nil
        else { return }
        showBadgeMenu(at: index)
    }

    /// The list of the colors of the badge at `location`, with the one it has now selected.
    func showBadgeMenu(at location: Int) {
        guard let span = core.session.badgeSpan(at: location) else { return }
        hideDate()
        hideCompletion()
        let rows = LinkSuggestion.badgeRows()
        badgeSpan = span
        show(rows, at: span.range.location)
        popup?.model.selected = BadgeColor.allCases.firstIndex(of: span.color) ?? 0
    }

    private func acceptBadge(at index: Int, span: BadgeSpan) {
        guard let view = popup, view.model.suggestions.indices.contains(index) else { return }
        let suggestion = view.model.suggestions[index]
        hideCompletion()
        suppressCompletion = true
        if suggestion.kind == .badgeRemove {
            core.session.removeBadge(span)
        } else if let color = BadgeColor(rawValue: suggestion.insertText) {
            core.session.recolorBadge(span, to: color)
        }
        textView.window?.makeFirstResponder(textView)
    }

    // MARK: Callouts

    /// A click left the caret at `index`: in the marker of a callout the list of colors and icons opens.
    func showCalloutMenu(forClickAt index: Int) {
        // A click behind the end of the line (the caret at the end of the marker) opens nothing; one on the right half
        // of the last character of the marker does, when text follows it.
        let line = (textView.string as NSString).lineParts(at: index).content
        guard !textView.hasMarkedText(), !isPlainText, core.highlight.lineKind(at: index) == .plain,
            let span = core.session.calloutSpan(at: index),
            index < NSMaxRange(span.range) || index < NSMaxRange(line)
        else { return }
        showCalloutMenu(at: index)
    }

    /// The colors (as the chips of badges), then "no icon" and the icons of the callout at `location`; the list
    /// opens on the color it has now.
    func showCalloutMenu(at location: Int) {
        guard let span = core.session.calloutSpan(at: location) else { return }
        hideDate()
        hideCompletion()
        var rows = CalloutVocabulary.colors.map { color in
            LinkSuggestion(
                kind: .badgeColor,
                title: Bundle.module.localizedString(forKey: "badge.\(color)", value: nil, table: nil),
                insertText: color)
        }
        rows.append(
            LinkSuggestion(
                kind: .badgeRemove, title: String(localized: "callout.noIcon", bundle: .module), insertText: "none",
                symbol: .closeCircle))
        rows += CalloutVocabulary.icons.map { LinkSuggestion(kind: .calloutClass, title: $0) }
        calloutSpan = span
        show(rows, at: span.range.location)
        popup?.model.selected = CalloutVocabulary.colors.firstIndex(of: span.color) ?? 0
    }

    private func acceptCalloutChoice(at index: Int, span: CalloutSpan) {
        guard let view = popup, view.model.suggestions.indices.contains(index) else { return }
        let choice = view.model.suggestions[index]
        hideCompletion()
        suppressCompletion = true
        // Choosing what the callout has already writes nothing (the session leaves the text alone).
        switch choice.kind {
        case .badgeColor: core.session.setCalloutColor(span, to: choice.insertText)
        case .badgeRemove: core.session.setCalloutIcon(span, to: nil)
        default: core.session.setCalloutIcon(span, to: choice.insertText)
        }
        textView.window?.makeFirstResponder(textView)
    }

    /// Arrow keys, Return, Tab and Escape while the list is shown. `true` when the key was used.
    func handleCompletionCommand(_ selector: Selector) -> Bool {
        // Return and Tab accept what belongs to the typed text, not the list of an older one.
        let accepting = [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:))]
        if accepting.contains(selector) { finishPendingSuggestions() }
        // Escape also dismisses a list that is still being computed and not on screen yet.
        if popup == nil, pendingSuggestions != nil, selector == #selector(NSResponder.cancelOperation(_:)) {
            hideCompletion()
            return true
        }
        guard let view = popup else { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            view.model.move(by: -1)
        case #selector(NSResponder.moveDown(_:)):
            view.model.move(by: 1)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            acceptSuggestion(at: view.model.selected)
        case #selector(NSResponder.cancelOperation(_:)):
            hideCompletion()
        default:
            return false
        }
        return true
    }

    // MARK: Underline of broken links

    /// Draws the state of the links again soon (typing is not slowed down by it).
    func scheduleLinkDecoration() {
        guard core.session.linkStateProvider != nil, !isPlainText else { return }
        decorationTask?.cancel()
        decorationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.decorateLinks()
        }
    }

    /// A link that points nowhere gets a dashed underline, an ambiguous one is orange. The underline is an
    /// attribute of the text storage (a rendering attribute of the layout does not draw one); the highlighting
    /// repaints the lines that were edited, so this runs again after every edit. The color is a rendering
    /// attribute, which the highlighting never touches.
    ///
    /// Only what differs from the text storage is written. An attribute edit of the whole storage would drop the
    /// layout of every paragraph (it runs after every pause in typing): the heights fall back to estimates, the
    /// text under the viewport moves and the visible area stays blank until the caret moves.
    private func decorateLinks() {
        guard let manager = textView.textLayoutManager, let content = manager.textContentManager,
            let storage = textView.textStorage
        else { return }
        let document = manager.documentRange
        let length = storage.length
        var unresolved: [NSRange] = []
        var ambiguous: [NSTextRange] = []
        for (link, state) in core.session.linkStates() where NSMaxRange(link.range) <= length {
            switch state {
            case .unresolved:
                unresolved.append(link.range)
            case .ambiguous:
                guard let start = content.location(document.location, offsetBy: link.range.location),
                    let end = content.location(start, offsetBy: link.range.length),
                    let range = NSTextRange(location: start, end: end)
                else { continue }
                ambiguous.append(range)
            case .resolved:
                break
            }
        }
        // Rendering attributes only redraw; they are cleared for the whole text only when some were set.
        if hasAmbiguousColors || !ambiguous.isEmpty {
            manager.removeRenderingAttribute(.foregroundColor, for: document)
            for range in ambiguous {
                manager.addRenderingAttribute(.foregroundColor, value: core.style.stateColor(.stateWarning), for: range)
            }
            hasAmbiguousColors = !ambiguous.isEmpty
        }
        let underlines = Self.underlineChanges(in: storage, wanted: unresolved)
        guard !underlines.remove.isEmpty || !underlines.add.isEmpty else { return }
        // One edit for each range: an edit that spans two far apart links would drop the layout of all between them.
        for range in underlines.remove {
            storage.beginEditing()
            storage.removeAttribute(.underlineStyle, range: range)
            storage.removeAttribute(.underlineColor, range: range)
            storage.endEditing()
        }
        for range in underlines.add {
            storage.beginEditing()
            storage.addAttributes(
                [
                    .underlineStyle: NSUnderlineStyle.single.union(.patternDash).rawValue,
                    .underlineColor: core.style.stateColor(.stateDanger),
                ], range: range)
            storage.endEditing()
        }
        // The edit invalidated the layout of these ranges only; the viewport lays them out again right away.
        manager.textViewportLayoutController.layoutViewport()
    }

    /// The ranges whose underline has to be removed (not wanted) and added (wanted, not there yet), so that the
    /// underline covers exactly `wanted` (sorted, not overlapping).
    static func underlineChanges(
        in storage: NSTextStorage, wanted: [NSRange]
    ) -> (remove: [NSRange], add: [NSRange]) {
        var remove: [NSRange] = []
        storage.enumerateAttribute(.underlineStyle, in: NSRange(location: 0, length: storage.length)) { value, run, _ in
            guard value != nil else { return }
            // What of the underlined run is not wanted.
            var start = run.location
            for range in wanted where NSMaxRange(range) > start && range.location < NSMaxRange(run) {
                if range.location > start { remove.append(NSRange(location: start, length: range.location - start)) }
                start = max(start, NSMaxRange(range))
            }
            if start < NSMaxRange(run) { remove.append(NSRange(location: start, length: NSMaxRange(run) - start)) }
        }
        var add: [NSRange] = []
        for range in wanted {
            var missing = false
            storage.enumerateAttribute(.underlineStyle, in: range) { value, _, stop in
                if value == nil {
                    missing = true
                    stop.pointee = true
                }
            }
            if missing { add.append(range) }
        }
        return (remove, add)
    }
}
#endif
