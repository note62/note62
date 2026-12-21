#if canImport(UIKit) && !canImport(AppKit)
import SwiftUI
import TasksKit
import UIKit

// The date sheet of the iOS editor (docs/07, "Výběr data a času v editoru"): the "Pick Date" suggestion of the bar
// after a typed `@`, and a tap on a date or a recurrence. Typing is never interrupted: `@tomorrow` still works by
// text, the sheet opens only from the suggestion or a tap.

extension EditorController {
    private var todayDate: TaskDate {
        TaskDate(EditorContext.todayText()) ?? TaskDate(Date(), in: .current) ?? TaskDate(year: 1970, month: 1, day: 1)!
    }

    /// Whether a date can be picked at `index`: an editable Markdown text, no text being composed, a plain line.
    private func allowsDates(at index: Int) -> Bool {
        textView.isEditable && textView.markedTextRange == nil && !core.configuration.isPlainText
            && core.highlight.lineKind(at: index) == .plain
    }

    /// The `@` typed before the caret, for the "Pick Date" suggestion of the bar.
    func typedDateContext() -> DatePickContext? {
        let selection = textView.selectedRange
        guard selection.length == 0, allowsDates(at: selection.location) else { return nil }
        return core.session.dateContext(at: selection.location, typingOnly: true)
    }

    /// The "Pick Date" suggestion was tapped.
    func pickTypedDate() {
        guard let context = typedDateContext() else { return }
        presentDateSheet(context, at: textView.selectedRange.location)
    }

    /// A tap on a date or a recurrence opens the sheet with its values, as a click does on the Mac.
    @objc func tappedText(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let index = hitIndex(at: gesture.location(in: textView)),
            allowsDates(at: index), let context = core.session.dateContext(at: index), context.origin != .typing
        else { return }
        presentDateSheet(context, at: index)
    }

    private func presentDateSheet(_ context: DatePickContext, at index: Int) {
        guard var presenter = presentingController() else { return }
        while let presented = presenter.presentedViewController {
            // A sheet that is already up (a second tap) is not stacked.
            if presented is UIHostingController<DateSheet> { return }
            presenter = presented
        }
        let today = todayDate
        let line = lineText(at: context.range.location)
        weak var host: UIHostingController<DateSheet>?
        let sheet = DateSheet(
            value: DatePicking.startValue(for: context, today: today), allowsRecurrence: context.allowsRecurrence,
            openEditor: false,
            set: { [weak self] value in self?.acceptDate(value, in: context, at: index, line: line) },
            close: { [weak self] in
                host?.dismiss(animated: true) { self?.textView.becomeFirstResponder() }
            })
        let controller = UIHostingController(rootView: sheet)
        controller.overrideUserInterfaceStyle = textView.overrideUserInterfaceStyle
        host = controller
        presenter.present(controller, animated: true)
    }

    /// Puts the value into the text when the line is still as it was when the sheet opened (the text may have
    /// changed meanwhile, for example by a sync: a new date or recurrence must not be overwritten by the values the
    /// sheet showed); else nothing is written.
    private func acceptDate(_ value: DatePickerValue, in context: DatePickContext, at index: Int, line: String?) {
        guard let now = core.session.dateContext(at: index, typingOnly: context.origin == .typing), now == context,
            let line, lineText(at: index) == line
        else { return }
        core.session.applyDate(value, in: now, today: todayDate)
    }

    /// The whole line at `index` of the text now.
    private func lineText(at index: Int) -> String? {
        let text = textView.text as NSString
        guard index <= text.length else { return nil }
        return text.substring(with: text.lineRange(for: NSRange(location: index, length: 0)))
    }

    /// The view controller of the editor, from the responder chain.
    private func presentingController() -> UIViewController? {
        var responder: UIResponder? = textView
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}
#endif
