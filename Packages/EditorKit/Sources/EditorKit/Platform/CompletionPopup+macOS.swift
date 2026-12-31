#if canImport(AppKit)
import AppKit
import IconKit
import IconKitUI
import SwiftUI
import ThemeKit

private struct CompletionList: View {
    let model: CompletionPopupModel
    var corners = ThemeStyle.Corners.standard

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
        .clipShape(corners.rect(8))
        .overlay(corners.rect(8).stroke(Color(nsColor: .separatorColor)))
        .accessibilityElement(children: .contain)
    }

    private var separator: some View {
        ThinDivider(color: Color(nsColor: .separatorColor))
            .padding(.horizontal, 6)
            .frame(height: CompletionPopupView.separatorHeight)
            .accessibilityHidden(true)
    }

    private func row(_ suggestion: LinkSuggestion, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            if let symbol = suggestion.rowSymbol {
                AppIconView(symbol)
                    .frame(width: 16)
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: 16, height: 1).accessibilityHidden(true)
            }
            if let color = suggestion.chipColor {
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
        .background(isSelected ? Color.accentColor : Color.clear, in: corners.rect(5))
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The list of suggestions, a subview of the text view that sits under the caret.
@MainActor
final class CompletionPopupView: NSView, EditorFloatingPanel {
    let model = CompletionPopupModel()
    private let host: NSHostingView<CompletionList>
    /// The radii of the theme of the editor.
    var corners = ThemeStyle.Corners.standard {
        didSet { if corners != oldValue { host.rootView.corners = corners } }
    }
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
