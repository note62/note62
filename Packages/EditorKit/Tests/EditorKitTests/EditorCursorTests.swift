#if canImport(AppKit)
import AppKit
import TasksKit
import Testing

@testable import EditorKit

@MainActor
@Suite("Cursor over floating panels")
struct EditorCursorTests {
    @Test("the arrow over a suggestion list, the I-beam over the text")
    func suggestionListCursor() {
        let textView = EditorTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let panel = CompletionPopupView(frame: NSRect(x: 100, y: 100, width: 340, height: 120))
        textView.addSubview(panel)
        #expect(textView.cursor(at: NSPoint(x: 150, y: 150)) == .arrow)
        #expect(textView.cursor(at: NSPoint(x: 20, y: 20)) == .iBeam)
        panel.isHidden = true
        #expect(textView.cursor(at: NSPoint(x: 150, y: 150)) == .iBeam)
    }

    @Test("the arrow over the date popup")
    func datePopupCursor() {
        let textView = EditorTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        let today = TaskDate(year: 2026, month: 12, day: 10)!
        let model = DatePopupModel(value: DatePickerValue(date: today, time: nil), today: today)
        let session = EditorSession(text: "", clock: ManualClock())
        let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        let panel = DatePopupView(model: model, palette: DatePanelPalette(tokens: controller.core.style.tokens))
        panel.setFrameOrigin(NSPoint(x: 50, y: 50))
        textView.addSubview(panel)
        let inside = NSPoint(x: 60, y: 60)
        #expect(textView.cursor(at: inside) == .arrow)
        #expect(textView.cursor(at: NSPoint(x: 10, y: 10)) == .iBeam)
    }
}
#endif
