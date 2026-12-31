import SharedUI
import SwiftUI
import ThemeKit

/// The "+" of the header in the tasks section: a small popover with a text field. Return writes `- [ ] text` into
/// today's daily note (the Inbox when the daily notes are off) through the quick capture of the session, and the
/// popover closes only when it was written; a failure stays in the popover with the text.
struct NewTaskButton: View {
    let session: VaultSession
    @State private var isOpen = false
    /// The draft stays when the popover is closed without sending it.
    @State private var text = ""
    /// A write that is still running: the popover can be closed and opened again meanwhile, so the state lives here,
    /// not in the form, or a second Return would add the same task again.
    @State private var isSaving = false

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            HeaderIcon(symbol: .add, isNew: true)
        }
        .buttonStyle(.plain)
        .help("New Task")
        .accessibilityLabel(Text("New Task"))
        // The form reads its colors in its own body, so the popover sets the palette around the whole view.
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            NewTaskForm(session: session, isOpen: $isOpen, text: $text, isSaving: $isSaving).solidPopover()
        }
    }
}

private struct NewTaskForm: View {
    let session: VaultSession
    @Binding var isOpen: Bool
    @Binding var text: String
    @Binding var isSaving: Bool
    @State private var failure: String?
    @FocusState private var focused: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Task", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { Task { await save() } }
                .accessibilityLabel(Text("Task"))
            if let failure {
                Text(failure).chromeFont(11.5).foregroundStyle(chrome.dangerText)
            } else {
                Text("Return adds the task to today's note.").chromeFont(11.5).foregroundStyle(chrome.muted)
            }
        }
        .padding(12)
        .frame(width: 280)
        .onAppear {
            failure = nil
            focused = true
        }
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        failure = nil
        defer { isSaving = false }
        let sent = text
        do {
            try await session.captureTaskToToday(sent)
            // Typing continues while the note is written: only what was sent leaves the field.
            let left = QuickCapture.draft(after: sent, current: text)
            text = left.text
            if left.close { isOpen = false }
        } catch QuickCaptureError.empty {
            // Nothing typed: nothing written, the popover stays.
        } catch QuickCaptureError.locked {
            failure = String(localized: "The note is protected, so nothing is written to it from here.")
        } catch QuickCaptureError.failed(let message) where !message.isEmpty {
            failure = message
        } catch {
            failure = String(localized: "The task could not be written to the vault.")
        }
    }
}
