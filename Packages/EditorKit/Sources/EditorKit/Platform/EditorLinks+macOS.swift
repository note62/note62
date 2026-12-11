#if canImport(AppKit)
import AppKit

// Suggestions for `[[` and the underline of links that point nowhere (docs/03).

extension EditorController {
    // MARK: Suggestions

    /// Looks at the caret after the edit has settled (the selection is where the typing left it).
    func scheduleCompletionCheck() {
        completionCheck?.cancel()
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
        guard selection.length == 0, textView.isEditable, !textView.hasMarkedText(),
            core.highlight.lineKind(at: selection.location) == .plain
        else {
            hideCompletion()
            hideDate()
            return
        }
        // A `@` that starts a date gets the date popover, not a list.
        if let context = core.session.dateContext(at: selection.location, typingOnly: true) {
            hideCompletion()
            showDate(context, at: selection.location)
            return
        }
        hideDate()
        guard let found = core.session.suggestions(at: selection.location) else {
            hideCompletion()
            return
        }
        completion = found.context
        show(found.suggestions, at: selection.location)
    }

    /// The caret moved: the list stays only while it is in the same `[[`.
    func validateCompletion() {
        let selection = textView.selectedRange()
        guard let context = completion, selection.length == 0,
            let now = core.session.completionContext(at: selection.location),
            now.stage == context.stage, now.range.location == context.range.location
        else {
            hideCompletion()
            return
        }
        completion = now
    }

    private func show(_ suggestions: [LinkSuggestion], at caret: Int) {
        let view: CompletionPopupView
        if let existing = popup {
            view = existing
        } else {
            view = CompletionPopupView(frame: .zero)
            view.model.onAccept = { [weak self] index in self?.acceptSuggestion(at: index) }
            textView.addSubview(view)
            popup = view
        }
        let keepSelection = view.model.suggestions.first == suggestions.first
        view.model.suggestions = suggestions
        if !keepSelection || view.model.selected >= suggestions.count { view.model.selected = 0 }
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
        popup?.removeFromSuperview()
        popup = nil
        completion = nil
    }

    private func acceptSuggestion(at index: Int) {
        guard let view = popup, let context = completion, view.model.suggestions.indices.contains(index) else { return }
        let suggestion = view.model.suggestions[index]
        hideCompletion()
        suppressCompletion = true
        core.session.accept(suggestion, in: context)
    }

    /// Arrow keys, Return, Tab and Escape while the list is shown. `true` when the key was used.
    func handleCompletionCommand(_ selector: Selector) -> Bool {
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
        guard core.session.linkStateProvider != nil else { return }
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
    private func decorateLinks() {
        guard let manager = textView.textLayoutManager, let content = manager.textContentManager,
            let storage = textView.textStorage
        else { return }
        let document = manager.documentRange
        manager.removeRenderingAttribute(.foregroundColor, for: document)
        let length = storage.length
        storage.beginEditing()
        storage.removeAttribute(.underlineStyle, range: NSRange(location: 0, length: length))
        storage.removeAttribute(.underlineColor, range: NSRange(location: 0, length: length))
        for (link, state) in core.session.linkStates() where NSMaxRange(link.range) <= length {
            switch state {
            case .unresolved:
                storage.addAttributes(
                    [
                        .underlineStyle: NSUnderlineStyle.single.union(.patternDash).rawValue,
                        .underlineColor: NSColor.systemRed,
                    ], range: link.range)
            case .ambiguous:
                guard let start = content.location(document.location, offsetBy: link.range.location),
                    let end = content.location(start, offsetBy: link.range.length),
                    let range = NSTextRange(location: start, end: end)
                else { continue }
                manager.addRenderingAttribute(.foregroundColor, value: NSColor.systemOrange, for: range)
            case .resolved:
                break
            }
        }
        storage.endEditing()
    }
}
#endif
