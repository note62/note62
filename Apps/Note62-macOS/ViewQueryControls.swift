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
            .background(RoundedRectangle(cornerRadius: AppButtonStyle.radius).fill(chrome.field.fill))
            .overlay(RoundedRectangle(cornerRadius: AppButtonStyle.radius).strokeBorder(chrome.field.border))
    }
}

/// A text field of the view editor: the text is applied when Return is pressed or the field loses focus, not on every
/// key. A field that goes away with the focus (its popover closes, the tab changes) reports no loss of focus and
/// applies the text then. When the change is refused the field shows the value the view has (`CommittedFieldModel`).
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
            .onDisappear(perform: send)
    }

    private func send() {
        Task { await field.commit(keepsRefused: keepsRefused, commit) }
    }
}

/// A small button with an icon, like the × that removes a row.
struct QueryIconButton: View {
    let symbol: AppIcon
    let label: LocalizedStringKey
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        AppIconButton(symbol, label: label, size: .small, action: action)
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
                AppIconView(.close, size: 9)
            }
        }
        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        .help(Text(removeLabel))
        .accessibilityLabel(Text(removeLabel))
        .accessibilityValue(Text(title))
    }
}

/// The labels of the rows of the editor.
enum QueryLabel: CaseIterable {
    case folder, tags, filters, sort, columns, groupBy, cards, lanesBy, laneOrder, dailyNotes

    var text: String {
        switch self {
        case .folder: String(localized: "Folder")
        case .tags: String(localized: "Tags")
        case .filters: String(localized: "Filters")
        case .sort: String(localized: "Sort")
        case .columns: String(localized: "Columns")
        case .groupBy: String(localized: "Group by")
        case .cards: String(localized: "Cards")
        case .lanesBy: String(localized: "Lanes by")
        case .laneOrder: String(localized: "Lane order")
        case .dailyNotes: String(localized: "Daily notes")
        }
    }

    /// The column is the same in all popovers: 92 points when every label fits into them, else 100 or more (#1566).
    static var columnWidth: CGFloat {
        let width = LabelColumn.width(of: allCases.map(\.text), size: 12, weight: .medium, least: 92, most: 130)
        return width > 92 ? max(100, width) : width
    }
}

/// A row of the editor: a label on the left, the controls beside it.
struct QueryRow<Content: View>: View {
    let label: QueryLabel
    @ViewBuilder let content: Content
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label.text)
                .chromeFont(12, .medium)
                .foregroundStyle(chrome.muted)
                .frame(width: QueryLabel.columnWidth, alignment: .leading)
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
