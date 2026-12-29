import Foundation

// The slash menu and the badges of the editor (docs/03).

extension EditorSession {
    /// The completion the caret is in: a link, the recurrence behind `every `, a tag behind `#`, an item of a
    /// directive line of a table. A CSV file is not Markdown: only its directive lines have suggestions.
    func completionContext(at caret: Int) -> LinkCompletionContext? {
        guard let buffer else { return nil }
        let text = buffer.text as NSString
        let directive = TableDirectiveCompletion.context(in: text, caret: caret, isCSV: isCSVFile)
        if isCSVFile { return directive }
        return directive
            ?? LinkCompletion.context(in: text, caret: caret) ?? CalloutCompletion.context(in: text, caret: caret)
            ?? BadgeCompletion.context(in: text, caret: caret)
            ?? TokenCompletion.context(in: text, caret: caret)
            ?? slashContext(in: text, caret: caret).map {
                LinkCompletionContext(stage: .slash, isEmbed: false, query: $0.query, range: $0.range, trailing: .open)
            }
    }

    func slashContext(in text: NSString, caret: Int) -> SlashContext? {
        SlashMenu.context(in: text, caret: caret)
    }

    /// The commands the menu offers here: "Attachment…" only where there is a picker.
    func slashItems(_ slash: SlashContext) -> [SlashItem] {
        let items = SlashMenu.items(
            matching: slash.query, isLineStart: slash.isLineStart, templates: templateProvider?() ?? [])
        let picks = hasAttachmentPicker?() ?? (attachmentPicker != nil)
        return picks ? items : items.filter { $0.followUp != .attachment }
    }

    /// A command of the slash menu: its text goes in place of the `/` and what was typed behind it. A badge then
    /// asks for its color; a date and a link go on with the popover or the suggestions the text starts.
    func acceptCommand(_ id: String, in context: LinkCompletionContext, buffer: EditorBuffer) {
        guard let item = SlashMenu.items.first(where: { $0.id == id }) ?? templateItem(id) else { return }
        if id.hasPrefix("template:") {
            insertTemplate(String(id.dropFirst("template:".count)), over: context.range)
            return
        }
        let slash = SlashContext(range: context.range, query: context.query, isLineStart: true)
        let edit = SlashMenu.edit(accepting: item, in: slash)
        buffer.applyCommand(edit)
        if item.followUp == .badge { buffer.showBadgeMenu(at: edit.selection.location) }
        if item.followUp == .attachment { requestAttachmentPicker() }
    }

    /// How many badges of the vault the slash menu offers.
    public static let usedBadgeLimit = 10

    /// The rows of the slash menu: the commands and, behind a typed query that finds "Badge", the badges the vault
    /// uses already (the new empty badge stays in front of them).
    func slashSuggestions(_ slash: SlashContext) -> [LinkSuggestion] {
        let items = slashItems(slash)
        var rows = items.map {
            LinkSuggestion(kind: .command, title: $0.title(), insertText: $0.id, symbol: $0.symbol, group: $0.group)
        }
        guard !slash.query.isEmpty, items.contains(where: { $0.id == "badge" }) else { return rows }
        rows += (badgeProvider?() ?? []).prefix(Self.usedBadgeLimit).map { badge in
            // The color is said under the text too: two colors of one text must not sound the same.
            LinkSuggestion(
                kind: .usedBadge(badge.color), title: badge.text,
                detail: Bundle.module.localizedString(forKey: "badge.\(badge.color.rawValue)", value: nil, table: nil),
                group: .usedBadges)
        }
        return rows
    }

    /// A command of the slash menu, a badge of the vault and the color of a badge typed by hand are no insertion into
    /// a link. `true` when `suggestion` was one of them.
    func acceptedByEditor(
        _ suggestion: LinkSuggestion, in context: LinkCompletionContext, buffer: EditorBuffer
    ) -> Bool {
        if suggestion.kind == .command {
            acceptCommand(suggestion.insertText, in: context, buffer: buffer)
        } else if case .usedBadge(let color) = suggestion.kind {
            buffer.applyCommand(BadgeCommands.badge(text: suggestion.insertText, color: color, over: context.range))
        } else if context.stage == .badge {
            guard let color = BadgeColor(rawValue: suggestion.insertText) else { return true }
            buffer.applyCommand(BadgeCommands.complete(color: color, over: context.range))
        } else {
            return false
        }
        return true
    }

    /// The command "Attachment…" (slash menu, menu, palette): asks the app to pick the files.
    public func requestAttachmentPicker() { attachmentPicker?() }

    /// Inserts the template at `path` over `range`, else over the selection, as one step of undo.
    public func insertTemplate(_ path: String, over range: NSRange? = nil) {
        let current = buffer?.text ?? text
        let length = (current as NSString).length
        var target = range ?? buffer.map { $0.currentSelection() ?? NSRange(location: length, length: 0) } ?? selection
        target.location = min(target.location, length)
        target.length = min(target.length, length - target.location)
        guard let edit = templateEdit?(path, current, target) else { return }
        if let buffer {
            buffer.applyCommand(edit)
        } else {
            applyTextChange(to: (current as NSString).replacingCharacters(in: edit.range, with: edit.replacement))
            selection = edit.selection
        }
    }

    /// Inserts `text` over the selection (at the caret) as one step of undo; the caret goes behind it.
    public func insertAtSelection(_ text: String) {
        guard !text.isEmpty else { return }
        guard let buffer else {
            // The view is gone for a moment (another tab of the phone): the text is changed at the last selection.
            let current = self.text as NSString
            // A caret that waits for the view (a note that opens to be written in) is where the text goes.
            if let pendingCaret { selection = NSRange(location: caretOffset(pendingCaret, in: current), length: 0) }
            let location = min(selection.location, current.length)
            let range = NSRange(location: location, length: min(selection.length, current.length - location))
            applyTextChange(to: current.replacingCharacters(in: range, with: text))
            selection = Self.insertion(of: text, over: range).selection
            return
        }
        let selected = buffer.currentSelection() ?? NSRange(location: (buffer.text as NSString).length, length: 0)
        buffer.applyCommand(Self.insertion(of: text, over: selected))
    }

    /// The edit that puts `text` over `selection`, with the caret behind it.
    static func insertion(of text: String, over selection: NSRange) -> TextEdit {
        let end = selection.location + (text as NSString).length
        return TextEdit(range: selection, replacement: text, selection: NSRange(location: end, length: 0))
    }

    func templateItem(_ id: String) -> SlashItem? {
        guard id.hasPrefix("template:") else { return nil }
        return SlashItem(
            id: id, english: id, czech: id, keywords: [], isBlock: true, symbol: .noteAdd, followUp: .none,
            group: .templates)
    }

    /// Whether accepting the command `id` starts something that has to be looked at after the edit (the date
    /// popover after `@`, the suggestions after `[[`).
    public func commandContinues(_ id: String) -> Bool {
        guard let item = SlashMenu.items.first(where: { $0.id == id }) else { return false }
        return item.followUp == .date || item.followUp == .link
    }

    // MARK: Badges

    /// The badge with the caret (or `location`) in it.
    public func badgeSpan(at location: Int) -> BadgeSpan? {
        guard let buffer else { return nil }
        return BadgeCommands.span(in: buffer.text as NSString, at: location)
    }

    // MARK: Callouts

    /// The marker of the callout with the caret (or `location`) in it.
    public func calloutSpan(at location: Int) -> CalloutSpan? {
        guard let buffer else { return nil }
        return CalloutCommands.span(in: buffer.text as NSString, at: location)
    }

    /// The callout gets another color (one step of undo); the braces are written when they are missing.
    public func setCalloutColor(_ span: CalloutSpan, to color: String) {
        guard let buffer else { return }
        guard let edit = CalloutCommands.setColor(span, to: color) else { return }
        buffer.applyCommand(edit)
    }

    /// The callout gets another icon, or none (`nil`).
    public func setCalloutIcon(_ span: CalloutSpan, to icon: String?) {
        guard let buffer else { return }
        guard let edit = CalloutCommands.setIcon(span, to: icon) else { return }
        buffer.applyCommand(edit)
    }

    /// Inserts a badge at the selection (the selected text becomes its text) and asks for its color.
    public func insertBadge() {
        guard let buffer else { return }
        let text = buffer.text as NSString
        let selection = buffer.currentSelection() ?? NSRange(location: text.length, length: 0)
        let edit = BadgeCommands.insert(color: .gray, in: text, selection: selection)
        buffer.applyCommand(edit)
        buffer.showBadgeMenu(at: edit.selection.location)
    }

    /// "Make Badge": the selected text becomes a badge of `color` (one step of undo).
    public func makeBadge(color: BadgeColor) {
        guard let buffer, let selection = buffer.currentSelection() else { return }
        let text = buffer.text as NSString
        guard BadgeCommands.canWrap(in: text, selection: selection) else { return }
        buffer.applyCommand(BadgeCommands.insert(color: color, in: text, selection: selection))
    }

    /// The badge gets another color (one step of undo).
    public func recolorBadge(_ span: BadgeSpan, to color: BadgeColor) {
        guard let buffer else { return }
        buffer.applyCommand(BadgeCommands.recolor(span, to: color, in: buffer.text as NSString))
    }

    /// The badge becomes plain text.
    public func removeBadge(_ span: BadgeSpan) {
        guard let buffer else { return }
        buffer.applyCommand(BadgeCommands.remove(span, in: buffer.text as NSString))
    }

    func caretOffset(_ target: CaretTarget, in text: NSString) -> Int {
        switch target {
        case .line(let line): CaretTarget.offset(ofLine: editorLine(line).value, in: text)
        case .end: text.length
        }
    }
}
