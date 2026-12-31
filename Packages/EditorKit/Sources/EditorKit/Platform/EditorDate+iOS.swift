#if canImport(UIKit) && !canImport(AppKit)
import SwiftUI
import TasksKit
import ThemeKit
import UIKit

// The date sheet of the iOS editor (docs/07, "Výběr data a času v editoru"): the "Pick Date" suggestion of the bar
// after a typed `@`, and a tap on a date or a recurrence. Typing is never interrupted: `@tomorrow` still works by
// text, the sheet opens only from the suggestion or a tap. The rules are `DateSheetRequest`; this only presents.

extension EditorController {
    private var todayDate: TaskDate {
        TaskDate(EditorContext.todayText()) ?? TaskDate(Date(), in: .current) ?? TaskDate(year: 1970, month: 1, day: 1)!
    }

    private var dateEditor: DateSheetRequest.Editor {
        DateSheetRequest.Editor(
            isEditable: textView.isEditable, isPlainText: core.configuration.isPlainText,
            isComposing: textView.markedTextRange != nil)
    }

    /// The `@` typed before the caret, for the "Pick Date" suggestion of the bar. The refresh of the bar after
    /// every key (`settled`) asks only what is cheap: while the tokenizer has work pending there is no suggestion
    /// (`onFullyStyled` asks again); opening the sheet asks for the kind of the line on the spot.
    func typedDateRequest(settled: Bool = true) -> DateSheetRequest? {
        let selection = textView.selectedRange
        guard
            let kind = settled
                ? core.highlight.settledLineKind(at: selection.location)
                : core.highlight.lineKind(at: selection.location)
        else { return nil }
        return DateSheetRequest.typed(
            in: textView.text as NSString, selection: selection, editor: dateEditor, lineKind: kind)
    }

    /// The "Pick Date" suggestion was tapped.
    func pickTypedDate() {
        guard let request = typedDateRequest(settled: false) else { return }
        presentDateSheet(request)
    }

    /// A tap on a date or a recurrence opens the sheet with its values, as a click does on the Mac.
    @objc func tappedText(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let index = hitIndex(at: gesture.location(in: textView)),
            let request = DateSheetRequest.tapped(
                in: textView.text as NSString, at: index, editor: dateEditor,
                lineKind: core.highlight.lineKind(at: index))
        else { return }
        presentDateSheet(request)
    }

    private func presentDateSheet(_ request: DateSheetRequest) {
        guard var presenter = presentingController() else { return }
        while let presented = presenter.presentedViewController {
            // A sheet that is already up (a second tap) is not stacked.
            if presented is UIHostingController<DateSheet> { return }
            presenter = presented
        }
        weak var host: UIHostingController<DateSheet>?
        let sheet = DateSheet(
            value: request.startValue(today: todayDate), allowsRecurrence: request.context.allowsRecurrence,
            openEditor: false, colors: core.style.dateSheetColors,
            set: { [weak self] value in
                // The caret goes behind the date (the buffer keeps the old selection for other edits): typing on
                // after the sheet must not land inside the new date.
                guard let self, let edit = core.session.applyDate(value, for: request, today: todayDate) else {
                    return
                }
                textView.selectedRange = edit.selection
            },
            close: { [weak self] in
                host?.dismiss(animated: true) { self?.textView.becomeFirstResponder() }
            })
        let controller = UIHostingController(rootView: sheet)
        controller.overrideUserInterfaceStyle = textView.overrideUserInterfaceStyle
        host = controller
        presenter.present(controller, animated: true)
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

extension EditorStyle {
    fileprivate var dateSheetColors: DateSheetColors {
        DateSheetColors(
            background: Color(tokens[.background].platformColor), bar: Color(tokens[.chrome].platformColor),
            accent: Color(tokens[.accent].platformColor),
            scheme: appearance == .dark ? .dark : .light, states: StateColors(tokens))
    }
}
#endif
