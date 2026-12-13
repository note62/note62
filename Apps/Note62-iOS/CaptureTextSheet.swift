import SharedUI
import SwiftUI

/// What the text of the quick capture becomes.
enum CaptureTextKind: Identifiable {
    case inbox
    case task

    var id: Self { self }
}

/// The sheet that asks for the text of a capture: a few lines for the Inbox, one line for a task.
struct CaptureTextSheet: View {
    let kind: CaptureTextKind
    let save: (String) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind == .inbox ? "To Inbox" : "New Task")
                .font(.headline)
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
            field
                .focused($focused)
                .padding(10)
                .background(palette.chrome, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border))
            HStack(spacing: 8) {
                ActionButton(title: "Cancel", action: cancel)
                Spacer()
                ActionButton(title: "Save", kind: .primary) { save(text) }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background)
        .presentationDetents([.medium])
        .onAppear { focused = true }
    }

    @ViewBuilder private var field: some View {
        if kind == .inbox {
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 120)
                .accessibilityLabel(Text("Text of the note"))
        } else {
            TextField("Task", text: $text)
                .submitLabel(.done)
                .onSubmit { save(text) }
                .accessibilityLabel(Text("Task"))
        }
    }
}
