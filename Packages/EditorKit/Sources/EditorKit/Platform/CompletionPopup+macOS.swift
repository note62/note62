#if canImport(AppKit)
import AppKit
import IconKit
import IconKitUI
import Observation
import SwiftUI

/// The state of the list of suggestions under the caret.
@MainActor
@Observable
final class CompletionPopupModel {
    var suggestions: [LinkSuggestion] = []
    var selected = 0
    @ObservationIgnored var onAccept: (Int) -> Void = { _ in }

    /// The rows a thin line is drawn above (the groups of the slash menu). A line is not a row: the selection and
    /// the clicks only know suggestions, so ↑ ↓ and the mouse skip it.
    var separators: Set<Int> { SlashMenu.separators(in: suggestions.map(\.group)) }

    func move(by offset: Int) {
        guard !suggestions.isEmpty else { return }
        selected = (selected + offset + suggestions.count) % suggestions.count
    }
}

private struct CompletionList: View {
    let model: CompletionPopupModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    let separators = model.separators
                    ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                        VStack(spacing: 0) {
                            if separators.contains(index) { separator }
                            Button {
                                model.onAccept(index)
                            } label: {
                                row(suggestion, isSelected: index == model.selected)
                            }
                            .buttonStyle(.plain)
                        }
                        .id(index)
                    }
                }
                .padding(4)
            }
            .onChange(of: model.selected) { proxy.scrollTo(model.selected) }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
        .accessibilityElement(children: .contain)
    }

    private var separator: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1)
            .padding(.horizontal, 6)
            .frame(height: CompletionPopupView.separatorHeight)
            .accessibilityHidden(true)
    }

    private func row(_ suggestion: LinkSuggestion, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            if let symbol = suggestion.symbol ?? Self.symbol(for: suggestion.kind) {
                AppIconView(symbol)
                    .frame(width: 16)
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: 16, height: 1).accessibilityHidden(true)
            }
            if suggestion.kind == .badgeColor, let color = BadgeColor(rawValue: suggestion.insertText) {
                // the color as the badge will look like
                Text(suggestion.title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(BadgeChip.foreground(color))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 1)
                    .background(BadgeChip.background(color), in: Capsule())
            } else {
                Text(suggestion.title)
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
            }
            Spacer(minLength: 8)
            if let detail = suggestion.detail {
                Text(detail)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .background(isSelected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func symbol(for kind: LinkSuggestion.Kind) -> AppIcon? {
        switch kind {
        case .note: .note
        case .attachment: .attachment
        case .heading: .number
        case .block: .quote
        case .create: .add
        case .recurrence: .sync
        case .tag: .number
        case .command: .slash
        case .badgeColor: .circleFilled
        case .badgeRemove: .trash
        case .calloutClass, .tableDirective: nil
        }
    }
}

/// The colors of a badge in the list of colors: those of the chip of the preview (`.badge-<color>`).
enum BadgeChip {
    static func background(_ color: BadgeColor) -> Color {
        switch color {
        case .gray: Color(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255).opacity(0.2)
        case .blue: Color(red: 0x0A / 255, green: 0x84 / 255, blue: 0xFF / 255).opacity(0.15)
        case .green: Color(red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255).opacity(0.15)
        case .yellow: Color(red: 0xFF / 255, green: 0xD6 / 255, blue: 0x0A / 255).opacity(0.25)
        case .orange: Color(red: 0xFF / 255, green: 0x9F / 255, blue: 0x0A / 255).opacity(0.2)
        case .red: Color(red: 0xFF / 255, green: 0x45 / 255, blue: 0x3A / 255).opacity(0.15)
        case .purple: Color(red: 0xBF / 255, green: 0x5A / 255, blue: 0xF2 / 255).opacity(0.15)
        }
    }

    static func foreground(_ color: BadgeColor) -> Color {
        switch color {
        case .gray: Color(nsColor: .secondaryLabelColor)
        case .blue: Color(red: 0x0A / 255, green: 0x64 / 255, blue: 0xD6 / 255)
        case .green: Color(red: 0x1B / 255, green: 0x8A / 255, blue: 0x38 / 255)
        case .yellow: Color(red: 0x8A / 255, green: 0x6D / 255, blue: 0x00 / 255)
        case .orange: Color(red: 0xB2 / 255, green: 0x5E / 255, blue: 0x00 / 255)
        case .red: Color(red: 0xC4 / 255, green: 0x25 / 255, blue: 0x1D / 255)
        case .purple: Color(red: 0x8A / 255, green: 0x38 / 255, blue: 0xB3 / 255)
        }
    }
}

/// The list of suggestions, a subview of the text view that sits under the caret.
@MainActor
final class CompletionPopupView: NSView, EditorFloatingPanel {
    let model = CompletionPopupModel()
    private let host: NSHostingView<CompletionList>
    static let rowHeight: CGFloat = 24
    static let visibleRows = 8
    /// The height of the line between two groups (the line and the space around it).
    static let separatorHeight: CGFloat = 9

    override init(frame: NSRect) {
        host = NSHostingView(rootView: CompletionList(model: model))
        super.init(frame: frame)
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func resetCursorRects() {
        addArrowCursorRect()
    }

    var height: CGFloat {
        let rows = min(model.suggestions.count, Self.visibleRows)
        let lines = model.separators.filter { $0 < rows && $0 > 0 }.count
        return CGFloat(rows) * Self.rowHeight + CGFloat(lines) * Self.separatorHeight + 8
    }
}
#endif
