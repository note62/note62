import SharedUI
import SwiftUI

/// The sheet that asks for the text of a capture: a few lines for the Inbox, one line for a task.
struct CaptureTextSheet: View {
    @Bindable var model: QuickCaptureModel
    let kind: QuickCaptureModel.TextKind
    @FocusState private var focused: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        ScrollsAtLargeText { sheet }
            .background(palette.background)
            .mediumDetentForTextSize()
            // A swipe must not throw away what was typed; Cancel does that on purpose.
            .interactiveDismissDisabled(!model.draft.isEmpty)
            .onAppear { focused = true }
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind == .inbox ? "To Inbox" : "New Task")
                .font(.headline)
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
            field
                .focused($focused)
                // What is being written is what was sent: no edits meanwhile.
                .disabled(model.isSaving)
                .padding(10)
                .background(palette.chrome, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border))
            if let failure = model.failure {
                Text(QuickCaptureText.message(for: failure))
                    .font(.callout)
                    .foregroundStyle(palette.dangerText)
            }
            HStack(spacing: 8) {
                ActionButton(title: "Cancel") { model.cancelText() }
                Spacer()
                ActionButton(title: "Save", kind: .primary, action: save)
                    .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isSaving)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var field: some View {
        if kind == .inbox {
            TextEditor(text: $model.draft)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 120)
                .accessibilityLabel(Text("Text of the note"))
        } else {
            TextField("Task", text: $model.draft)
                .submitLabel(.done)
                .onSubmit(save)
                .accessibilityLabel(Text("Task"))
        }
    }

    private func save() {
        Task { await model.submitText() }
    }
}
