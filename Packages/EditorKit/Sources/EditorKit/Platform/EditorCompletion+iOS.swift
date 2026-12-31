#if canImport(UIKit) && !canImport(AppKit)
import UIKit

// The suggestions of the iOS editor (docs/03, "Našeptávání"): what is offered is `EditorCore.typingCompletion`,
// as on the Mac. This only shows it, in the bar above the software keyboard or, with a hardware keyboard, at
// the caret.

/// The keys of the hardware keyboard the list at the caret takes.
enum SuggestionKey {
    case up, down, accept, acceptByTab, dismiss
}

extension EditorController {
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

    func refreshCompletion() {
        // An editor nobody types into (an edit of the app, a merge) offers nothing.
        guard textView.isFirstResponder else {
            hideCompletion()
            return
        }
        let now = core.typingCompletion(
            at: textView.selectedRange, isEditable: textView.isEditable,
            isComposing: textView.markedTextRange != nil)
        // A date is offered by the "Pick Date" button of the bar (`refreshBar`), never by a list.
        switch now {
        case .none, .date:
            hideCompletion()
        case .list(let context, let suggestions):
            showList(suggestions, context: context)
        case .deferred(let pending):
            // The list of this link stays until the new one is ready; a list of something else goes at once.
            if badgeSpan != nil || completion?.continues(in: pending.context) == false { hideCompletion() }
            pendingSuggestions = pending
            // With a hardware keyboard the list takes its keys already while it is computed.
            if textView.inputAccessoryView == nil {
                textView.suggestionKeyHandler = { [weak self] key in self?.handle(key) }
            }
            completionCheck = Task { @MainActor [weak self] in
                let found = await pending.answer()
                guard !Task.isCancelled else { return }
                self?.deliver(found, for: pending)
            }
        }
    }

    private func showList(_ suggestions: [LinkSuggestion], context: LinkCompletionContext) {
        let wasMenu = badgeSpan != nil
        badgeSpan = nil
        completion = context
        show(suggestions, keepingSelection: !wasMenu)
    }

    private func deliver(_ suggestions: [LinkSuggestion], for pending: PendingSuggestions) {
        pendingSuggestions = nil
        guard textView.isFirstResponder,
            core.isCurrent(
                pending, at: textView.selectedRange, isEditable: textView.isEditable,
                isComposing: textView.markedTextRange != nil)
        else {
            if !isShowingSuggestions { textView.suggestionKeyHandler = nil }
            return
        }
        if suggestions.isEmpty {
            hideCompletion()
        } else {
            showList(suggestions, context: pending.context)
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

    /// The caret moved: the list stays only while it is in the same completion (or badge).
    func validateCompletion() {
        let selection = textView.selectedRange
        if let span = badgeSpan {
            let now = selection.length == 0 ? core.session.badgeSpan(at: selection.location) : nil
            if let now, now.range.location == span.range.location { badgeSpan = now } else { hideCompletion() }
            return
        }
        // The first list of a link may still be computed: the caret moving inside it does not stop that.
        if completion == nil, selection.length == 0, isStillAwaited(at: selection.location) { return }
        guard let context = completion, selection.length == 0,
            let now = core.session.completionContext(at: selection.location), context.continues(in: now)
        else {
            hideCompletion()
            return
        }
        completion = now
    }

    var isShowingSuggestions: Bool { completion != nil || badgeSpan != nil }

    func hideCompletion() {
        completionCheck?.cancel()
        pendingSuggestions = nil
        completion = nil
        badgeSpan = nil
        announced = nil
        suggestionPanel.model.clear()
        textView.suggestionKeyHandler = nil
        guard suggestionPanel.superview != nil else { return }
        accessoryBar.hideSuggestions()
        suggestionPanel.removeFromSuperview()
    }

    private func show(_ suggestions: [LinkSuggestion], keepingSelection: Bool) {
        suggestionPanel.model.show(suggestions, keepingSelection: keepingSelection)
        layoutSuggestions()
        announceSuggestions()
    }

    /// Puts the panel where the keyboard in use wants it; also after the text size or the width changed.
    func layoutSuggestions() {
        guard isShowingSuggestions else { return }
        let panel = suggestionPanel
        // The bar is not there with a hardware keyboard.
        let atCaret = textView.inputAccessoryView == nil
        panel.marksSelection = atCaret
        panel.update(style: core.style, traits: textView.traitCollection)
        if atCaret {
            showAtCaret()
        } else {
            textView.suggestionKeyHandler = nil
            panel.layer.borderWidth = 0
            panel.layer.cornerRadius = 0
            // A phone on its side has little left above the keyboard.
            let compact = textView.traitCollection.verticalSizeClass == .compact
            let height = panel.height(for: textView.traitCollection, maxHeight: compact ? 110 : 220)
            if accessoryBar.showSuggestions(panel, height: height) {
                // The text above the taller bar is shorter: keep the caret in sight.
                Task { [weak self] in
                    guard let self else { return }
                    textView.scrollRangeToVisible(textView.selectedRange)
                }
            }
        }
    }

    private func showAtCaret() {
        let panel = suggestionPanel
        accessoryBar.hideSuggestions()
        guard let caret = textView.selectedTextRange?.start else { return }
        if panel.superview !== textView {
            panel.translatesAutoresizingMaskIntoConstraints = true
            textView.addSubview(panel)
        }
        textView.bringSubviewToFront(panel)
        panel.layer.borderWidth = 1
        panel.layer.cornerRadius = core.style.tokens.style.corners.radius(8)
        let visible = textView.bounds.inset(by: textView.adjustedContentInset)
        let height = panel.height(for: textView.traitCollection, maxHeight: 360)
        panel.frame = SuggestionListLayout.popupFrame(
            caret: textView.caretRect(for: caret), visible: visible, size: CGSize(width: 360, height: height))
        textView.suggestionKeyHandler = { [weak self] key in self?.handle(key) }
    }

    func handle(_ key: SuggestionKey) {
        // A key pressed before the list is there computes it at once.
        if key != .dismiss { finishPendingSuggestions() }
        // Nothing to offer after all: Return and Tab do what they do without a list.
        if !isShowingSuggestions, key == .accept || key == .acceptByTab {
            typeWithoutSuggestions(isTab: key == .acceptByTab)
            return
        }
        let model = suggestionPanel.model
        switch key {
        case .up, .down:
            model.move(by: key == .up ? -1 : 1)
            guard model.suggestions.indices.contains(model.selected) else { return }
            announce(model.suggestions[model.selected].title)
        case .accept, .acceptByTab: acceptSuggestion(at: model.selected)
        case .dismiss: hideCompletion()
        }
    }

    private func typeWithoutSuggestions(isTab: Bool) {
        if isTab {
            if !handle(KeyChord("tab")) { textView.insertText("\t") }
        } else if !run(.newline, selection: textView.selectedRange) {
            textView.insertText("\n")
        }
    }

    func acceptSuggestion(at index: Int) {
        let model = suggestionPanel.model
        guard textView.markedTextRange == nil, textView.isEditable, model.suggestions.indices.contains(index)
        else { return }
        let suggestion = model.suggestions[index]
        if let span = badgeSpan {
            hideCompletion()
            suppressCompletion = true
            if suggestion.kind == .badgeRemove {
                core.session.removeBadge(span)
            } else if let color = BadgeColor(rawValue: suggestion.insertText) {
                core.session.recolorBadge(span, to: color)
            }
            suppressCompletion = false
            return
        }
        guard let context = completion else { return }
        // The suggestions of `[[` start from the text a command inserts: they have to be seen.
        let continues = suggestion.kind == .command && core.session.commandContinues(suggestion.insertText)
        hideCompletion()
        suppressCompletion = !continues
        core.session.accept(suggestion, in: context)
        suppressCompletion = false
        // "Today's date" goes on with the date sheet, as the popover opens on the Mac.
        if continues, typedDateRequest(settled: false) != nil { pickTypedDate() }
    }

    /// A badge was just inserted: the list of its colors.
    func showBadgeMenu(at location: Int) {
        guard let span = core.session.badgeSpan(at: location) else { return }
        hideCompletion()
        badgeSpan = span
        show(LinkSuggestion.badgeRows(), keepingSelection: false)
        suggestionPanel.model.selected = BadgeColor.allCases.firstIndex(of: span.color) ?? 0
    }

    /// VoiceOver says how many suggestions there are and the first of them, once for each change.
    private func announceSuggestions() {
        guard let message = CompletionPopupModel.announcement(of: suggestionPanel.model.suggestions),
            message != announced
        else { return }
        announced = message
        announce(message)
    }

    /// Queued behind what VoiceOver is saying, so that the echo of the typed key is not cut off.
    private func announce(_ message: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        UIAccessibility.post(
            notification: .announcement,
            argument: NSAttributedString(
                string: message, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }
}
#endif
