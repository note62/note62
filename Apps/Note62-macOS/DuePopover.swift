import EditorKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The popover that changes the due date of a task in a view (docs/07, "Výběr data a času"). It is the date picker
/// of the editor (`DatePickerPanel`): quick choices, the calendar, the time, and the buttons "Remove date", "Cancel"
/// and "Set". A quick choice of a day applies at once. The window is as wide as the calendar, on a solid background
/// (no translucent material).
struct DuePopover: View {
    let due: TaskDue?
    let apply: (TaskDue?) -> Void
    @Environment(\.chrome) private var chrome
    @Environment(\.dismiss) private var dismiss
    @State private var model: DatePopupModel

    init(due: TaskDue?, apply: @escaping (TaskDue?) -> Void) {
        self.due = due
        self.apply = apply
        let today = TaskDates.day(Date()) ?? due?.date ?? TaskDate(year: 1970, month: 1, day: 1)!
        let model = DatePopupModel(
            value: DatePickerValue(date: due?.date ?? today, time: due?.time), allowsRecurrence: false, today: today,
            mode: .edit(canRemove: due != nil))
        model.onAccept = { value in apply(TaskDue(date: value.date, time: value.time)) }
        model.onRemove = { apply(nil) }
        _model = State(initialValue: model)
    }

    var body: some View {
        DatePickerPanel(model: model, palette: Self.palette(chrome), capturesKeys: true)
            .onAppear { model.onCancel = { dismiss() } }
    }

    /// The colors of the date picker from the palette of the window.
    static func palette(_ chrome: ChromePalette) -> DatePanelPalette {
        DatePanelPalette(
            background: chrome.chrome, text: chrome.text, muted: chrome.muted, faint: chrome.faint,
            accent: chrome.accent, border: chrome.border, field: chrome.control, danger: chrome.dangerText,
            buttons: AppButtonColors(chrome))
    }
}

// MARK: - Solid popovers

extension View {
    /// The window of a popover is the solid color of the chrome, not the translucent material of the system.
    ///
    /// The popover and its AppKit controls (a `List`, a checkbox, a text editor) are drawn in the scheme of its
    /// palette (#1000): a popover of the note bar has the palette of the page, which in the mixed appearance is not
    /// the one of the window. `pinsScheme: false` only for `themedSheet`, which gives the sheet the scheme of the mode
    /// itself and reads the palette below it (pinning it here would keep a sheet in "system" mode in the old scheme).
    func solidPopover(pinsScheme: Bool = true) -> some View {
        modifier(SolidPopover(pinsScheme: pinsScheme))
    }
}

private struct SolidPopover: ViewModifier {
    let pinsScheme: Bool
    @Environment(\.chrome) private var frame

    /// A popover is its own surface: the general palette, not the one of the part of the window it opens from.
    func body(content: Content) -> some View {
        let chrome = frame.scoped(to: .page)
        return
            content
            .environment(\.chrome, chrome)
            .systemControlColors(of: chrome)
            .background(chrome.chrome)
            .environment(\.colorScheme, chrome.colorScheme)
            .presentationBackground(chrome.chrome)
            .preferredColorScheme(pinsScheme ? chrome.colorScheme : nil)
    }
}
