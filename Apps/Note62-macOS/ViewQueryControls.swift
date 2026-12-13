import SharedUI
import SwiftUI
import ThemeKit

/// A text field in the one style of the app: a small rounded field on the control color.
struct QueryFieldStyle: ViewModifier {
    var width: CGFloat?
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(chrome.font(12))
            .padding(.horizontal, 7)
            .frame(width: width, height: AppButtonStyle.height)
            .background(RoundedRectangle(cornerRadius: AppButtonStyle.radius).fill(chrome.control))
            .overlay(RoundedRectangle(cornerRadius: AppButtonStyle.radius).strokeBorder(chrome.border))
    }
}

/// A text field of the view editor: the text is applied when Return is pressed or the field loses focus, not on every
/// key. When the change is refused the field shows the value the view has (`CommittedFieldModel`).
struct QueryTextField: View {
    let placeholder: LocalizedStringKey
    let value: String
    var width: CGFloat?
    /// A field that adds something keeps the text that was refused, so that it can be corrected.
    var keepsRefused = false
    /// Applies the text; returns whether it was accepted.
    let commit: @MainActor (String) async -> Bool
    @Environment(\.chrome) private var chrome
    @State private var field = CommittedFieldModel()
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: Binding(get: { field.draft }, set: { field.draft = $0 }))
            .modifier(QueryFieldStyle(width: width))
            .focused($focused)
            .onSubmit { send() }
            .onChange(of: focused) { if !focused { send() } }
            .onChange(of: value, initial: true) { field.valueChanged(value) }
    }

    private func send() {
        Task { await field.commit(keepsRefused: keepsRefused, commit) }
    }
}

/// A small button with an icon, like the × that removes a row.
struct QueryIconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
        }
        .buttonStyle(AppButtonStyle(.text, palette: chrome))
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }
}

/// A removable item of a list (a tag, a column) as a button.
struct QueryChip: View {
    let title: String
    let removeLabel: LocalizedStringKey
    let remove: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        Button(action: remove) {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
            }
        }
        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        .help(Text(removeLabel))
        .accessibilityLabel(Text(removeLabel))
        .accessibilityValue(Text(title))
    }
}

/// A row of the editor: a label on the left, the controls beside it.
struct QueryRow<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title)
                .chromeFont(12, .medium)
                .foregroundStyle(chrome.muted)
                .frame(width: 92, alignment: .leading)
                .frame(minHeight: AppButtonStyle.height)
            VStack(alignment: .leading, spacing: 6) { content }
            Spacer(minLength: 0)
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }
    var isBlank: Bool { trimmed.isEmpty }
}
