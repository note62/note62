import AppKit
import EditorKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The popover that changes the due date of a task in a view (docs/07, "Výběr data a času"). It is the date picker
/// of the editor (`DatePickerPanel`): quick choices, the calendar, the time, for a task the Repeat row with its
/// custom editor, and the buttons "Remove date", "Cancel" and "Set". A quick choice of a day applies at once. The
/// window is as wide as the calendar, on a solid background (no translucent material).
struct DuePopover: View {
    @Environment(\.chrome) private var chrome
    @Environment(\.dismiss) private var dismiss
    @State private var model: DatePopupModel
    /// Closes a popover that SwiftUI does not present (an `NSPopover` over the preview); nil uses `dismiss`.
    private let close: (() -> Void)?

    /// The due date only (the quick entry of a task has its own Repeat chip).
    init(due: TaskDue?, apply: @escaping (TaskDue?) -> Void) {
        let today = TaskDates.day(Date()) ?? due?.date ?? TaskDate(year: 1970, month: 1, day: 1)!
        let model = DatePopupModel(
            value: DatePickerValue(date: due?.date ?? today, time: due?.time), allowsRecurrence: false, today: today,
            mode: .edit(canRemove: due != nil))
        model.onAccept = { value in apply(TaskDue(date: value.date, time: value.time)) }
        model.onRemove = { apply(nil) }
        _model = State(initialValue: model)
        close = nil
    }

    /// The due date and the repeat of a task: `set` gets the chosen value, "Remove date" (`remove`) keeps the
    /// repeat. `customRecurrence` opens it with the recurrence editor ("Custom…" of the Repeat menu).
    init(
        task: TaskItem, customRecurrence: Bool = false, close: (() -> Void)? = nil,
        set: @escaping (DatePickerValue) -> Void, remove: @escaping () -> Void
    ) {
        let due = task.due
        let today = TaskDates.day(Date()) ?? due?.date ?? TaskDate(year: 1970, month: 1, day: 1)!
        let model = DatePopupModel(
            value: DatePickerValue(date: due?.date ?? today, time: due?.time, recurrence: task.recurrence),
            allowsRecurrence: true, today: today, mode: .edit(canRemove: due != nil))
        if customRecurrence { model.chooseRecurrence(.custom) }
        model.onAccept = set
        model.onRemove = remove
        _model = State(initialValue: model)
        self.close = close
    }

    var body: some View {
        DatePickerPanel(model: model, palette: Self.palette(chrome), capturesKeys: true)
            .onAppear {
                model.onCancel = { [close, dismiss] in
                    if let close { close() } else { dismiss() }
                }
            }
    }

    /// The colors of the date picker from the palette of the window.
    static func palette(_ chrome: ChromePalette) -> DatePanelPalette {
        DatePanelPalette(
            background: chrome.chrome, text: chrome.text, muted: chrome.muted, faint: chrome.faint,
            accent: chrome.accent, border: chrome.border, field: chrome.field.fill, fieldBorder: chrome.field.border,
            danger: chrome.dangerText, buttons: AppButtonColors(chrome))
    }
}

/// "Custom…" of the Repeat menu of the preview (a task of the note or of a ```` ```tasks ```` block, docs/07): the
/// date picker of the task with its recurrence editor, in a popover at the pointer.
@MainActor
enum PreviewSchedulePopover {
    /// What opens the popover over the preview of `host` (`PreviewHost.editSchedule`).
    static func presenter(_ host: PreviewHost, _ chrome: ChromePalette) -> @MainActor (TaskScheduleRequest) -> Void {
        { [weak host] request in
            guard let host else { return }
            show(request, in: host.controller.webView, chrome: chrome)
        }
    }

    static func show(_ request: TaskScheduleRequest, in view: NSView, chrome: ChromePalette) {
        let popover = NSPopover()
        popover.behavior = .transient
        let close: () -> Void = { [weak popover] in popover?.performClose(nil) }
        let content = DuePopover(
            task: request.task, customRecurrence: true, close: close,
            set: { value in
                close()
                request.apply(value)
            },
            remove: {
                close()
                request.apply(nil)
            }
        )
        .solidPopover()
        .environment(\.chrome, chrome)
        let hosting = NSHostingController(rootView: content)
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        let anchor = CGRect(origin: request.point, size: CGSize(width: 1, height: 1))
        popover.show(relativeTo: anchor, of: view, preferredEdge: .maxY)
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

    /// A popover is its own surface: the palette of a dialog, not the one of the part of the window it opens from.
    func body(content: Content) -> some View {
        let chrome = frame.onDialog()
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
