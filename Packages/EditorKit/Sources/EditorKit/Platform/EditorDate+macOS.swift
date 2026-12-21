#if canImport(AppKit)
import AppKit
import TasksKit

// The date popover of the editor (docs/07, "Výběr data a času v editoru"): after `@`, and on a click on a date.

extension EditorController {
    private var todayDate: TaskDate {
        TaskDate(EditorContext.todayText()) ?? TaskDate(year: 1970, month: 1, day: 1) ?? TaskDate(Date(), in: .current)!
    }

    /// A click left the caret at `index`: when it is in a date, the popover opens with that date.
    func showDatePopup(forClickAt index: Int) {
        guard !textView.hasMarkedText(), !isPlainText, core.highlight.lineKind(at: index) == .plain,
            let context = core.session.dateContext(at: index)
        else {
            hideDate()
            return
        }
        hideCompletion()
        showDate(context, at: index)
    }

    func showDate(_ context: DatePickContext, at caret: Int) {
        dateContext = context
        let start = DatePicking.startValue(for: context, today: todayDate)
        let view: DatePopupView
        if let existing = datePopup {
            view = existing
            // Typing goes on: the date follows the word that is typed (`@zít` → tomorrow); the choices stay.
            if context.origin == .typing, let resolved = DatePicking.resolve(context.query, today: todayDate) {
                view.model.value.date = resolved
            }
            view.model.allowsRecurrence = context.allowsRecurrence
        } else {
            let model = DatePopupModel(value: start, allowsRecurrence: context.allowsRecurrence, today: todayDate)
            model.onAccept = { [weak self] value in self?.acceptDate(value) }
            model.onCancel = { [weak self] in self?.cancelDate() }
            model.onRefocus = { [weak self] in
                guard let self else { return }
                textView.window?.makeFirstResponder(textView)
            }
            model.onLayoutChange = { [weak self] in
                // The panel is measured after SwiftUI has drawn the new rows.
                DispatchQueue.main.async {
                    guard let self, let view = self.datePopup, let context = self.dateContext else { return }
                    view.remeasure()
                    self.position(view, at: context.range.location)
                }
            }
            view = DatePopupView(model: model, palette: DatePanelPalette(tokens: core.style.tokens))
            textView.addSubview(view)
            datePopup = view
        }
        position(view, at: caret)
    }

    private func position(_ view: DatePopupView, at caret: Int) {
        view.fit(maxHeight: max(160, textView.visibleRect.height - 16))
        let size = view.frame.size
        var caretRect = NSRect(x: textView.textContainerInset.width, y: 0, width: 1, height: 16)
        if let window = textView.window {
            var actual = NSRange()
            let screen = textView.firstRect(
                forCharacterRange: NSRange(location: caret, length: 0), actualRange: &actual)
            caretRect = textView.convert(window.convertFromScreen(screen), from: nil)
        }
        let visible = textView.visibleRect
        var originY = caretRect.maxY + 2
        if originY + size.height > visible.maxY { originY = max(visible.minY, caretRect.minY - size.height - 2) }
        let originX = min(max(visible.minX + 8, caretRect.minX), max(visible.minX + 8, visible.maxX - size.width - 8))
        view.frame = NSRect(origin: NSPoint(x: originX, y: originY), size: size)
    }

    func hideDate() {
        datePopup?.removeFromSuperview()
        datePopup = nil
        dateContext = nil
    }

    private func cancelDate() {
        hideDate()
        textView.window?.makeFirstResponder(textView)
    }

    private func acceptDate(_ value: DatePickerValue) {
        guard let context = dateContext else { return }
        hideDate()
        suppressCompletion = true
        core.session.applyDate(value, in: context, today: todayDate)
        suppressCompletion = false
        textView.window?.makeFirstResponder(textView)
    }

    /// The caret moved: the popover stays only while it is in the same date.
    func validateDate() {
        let selection = textView.selectedRange()
        guard let context = dateContext, selection.length == 0,
            let now = core.session.dateContext(at: selection.location), now.range.location == context.range.location
        else {
            hideDate()
            return
        }
        dateContext = now
    }

    /// Arrow keys (a day, a week), Page Up and Down (a month), Return, Tab (to the time) and Escape while the
    /// popover is shown. `true` when the key was used.
    func handleDateCommand(_ selector: Selector) -> Bool {
        guard let view = datePopup else { return false }
        let model = view.model
        switch selector {
        case #selector(NSResponder.moveLeft(_:)): model.move(days: -1)
        case #selector(NSResponder.moveRight(_:)): model.move(days: 1)
        case #selector(NSResponder.moveUp(_:)): model.move(days: -7)
        case #selector(NSResponder.moveDown(_:)): model.move(days: 7)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): model.move(months: -1)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): model.move(months: 1)
        case #selector(NSResponder.insertNewline(_:)): model.accept()
        case #selector(NSResponder.insertTab(_:)): model.focusTime = true
        case #selector(NSResponder.cancelOperation(_:)): hideDate()
        default: return false
        }
        return true
    }
}
#endif
