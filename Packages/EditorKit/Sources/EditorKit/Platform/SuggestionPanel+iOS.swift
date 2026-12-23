#if canImport(UIKit) && !canImport(AppKit)
import IconKit
import IconKitUI
import SwiftUI
import ThemeKit
import UIKit

/// The list of suggestions on iOS (docs/03): rows that insert on a tap and a button that closes it. The bar
/// above the software keyboard shows it over its buttons; with a hardware keyboard it floats at the caret.
@MainActor
final class SuggestionPanel: UIView {
    let model = CompletionPopupModel()
    /// The list was closed by its button or the escape gesture of VoiceOver.
    var close: () -> Void = {}
    /// Whether the row the arrows stand on is marked (there are arrows only with a hardware keyboard).
    var marksSelection = false
    private var content: (UIView & UIContentView)?
    private var style: EditorStyle?

    static let separatorHeight: CGFloat = 9

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        accessibilityLabel = String(localized: "completion.label", bundle: .module)
        accessibilityContainerType = .semanticGroup
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The height of one row: a finger can hit it, and it follows Dynamic Type. At the accessibility sizes the
    /// detail stands under the title.
    static func rowHeight(for traits: UITraitCollection) -> CGFloat {
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
        guard traits.preferredContentSizeCategory.isAccessibilityCategory else { return max(44, ceil(body) + 16) }
        let detail = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).lineHeight
        return ceil(body + detail) + 16
    }

    /// The height of the list, at most `maxHeight` (the rest is scrolled to).
    func height(for traits: UITraitCollection, maxHeight: CGFloat) -> CGFloat {
        SuggestionListLayout.height(
            rows: model.suggestions.count, separators: model.separators,
            rowHeight: Self.rowHeight(for: traits), separatorHeight: Self.separatorHeight, maxHeight: maxHeight)
    }

    /// Draws the rows again with the colors of `style` and the text size of `traits`.
    func update(style: EditorStyle, traits: UITraitCollection) {
        self.style = style
        backgroundColor = style.tokens[.chrome].platformColor
        layer.borderColor = style.tokens[.border].platformColor.cgColor
        overrideUserInterfaceStyle = style.appearance == .dark ? .dark : .light
        let rows = SuggestionRows(
            model: model, rowHeight: Self.rowHeight(for: traits),
            isStacked: traits.preferredContentSizeCategory.isAccessibilityCategory, marksSelection: marksSelection,
            text: Color(uiColor: style.tokens[.text].platformColor), accent: Color(uiColor: style.cursorColor),
            close: { [weak self] in self?.close() })
        let configuration = UIHostingConfiguration { rows }.margins(.all, 0)
        if let content {
            content.configuration = configuration
        } else {
            let view = configuration.makeContentView()
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
            content = view
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }
}

private struct SuggestionRows: View {
    let model: CompletionPopupModel
    let rowHeight: CGFloat
    let isStacked: Bool
    let marksSelection: Bool
    let text: Color
    let accent: Color
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        let separators = model.separators
                        ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                            VStack(spacing: 0) {
                                if separators.contains(index) {
                                    ThinDivider(color: Color(uiColor: .separator))
                                        .padding(.horizontal, 12)
                                        .frame(height: SuggestionPanel.separatorHeight)
                                        .accessibilityHidden(true)
                                }
                                Button {
                                    model.onAccept(index)
                                } label: {
                                    row(suggestion, isSelected: marksSelection && index == model.selected)
                                }
                                .buttonStyle(.plain)
                            }
                            .id(index)
                        }
                    }
                }
                .onChange(of: model.selected) { proxy.scrollTo(model.selected) }
                // Another list starts at its top.
                .onChange(of: model.suggestions.first) { proxy.scrollTo(model.selected, anchor: .top) }
            }
            Button(action: close) {
                AppIconView(.close)
                    .foregroundStyle(text)
                    .frame(width: 44, height: min(rowHeight, 44))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("completion.close", bundle: .module))
        }
    }

    private func row(_ suggestion: LinkSuggestion, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if let symbol = suggestion.rowSymbol {
                    AppIconView(symbol)
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(minWidth: 20)
            .foregroundStyle(text.opacity(0.7))
            .accessibilityHidden(true)
            let layout =
                isStacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                title(suggestion)
                if !isStacked { Spacer(minLength: 8) }
                if let detail = suggestion.detail {
                    Text(detail)
                        .font(.caption)
                        .lineLimit(isStacked ? nil : 1)
                        .truncationMode(.head)
                        .foregroundStyle(text.opacity(0.7))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        // At the accessibility sizes a row grows with its whole text (the list scrolls).
        .frame(minHeight: rowHeight, maxHeight: isStacked ? nil : rowHeight)
        .background(isSelected ? accent.opacity(0.22) : Color.clear)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private func title(_ suggestion: LinkSuggestion) -> some View {
        if suggestion.kind == .badgeColor, let color = BadgeColor(rawValue: suggestion.insertText) {
            // the color as the badge will look like
            Text(suggestion.title)
                .font(.body.weight(.semibold))
                .lineLimit(isStacked ? nil : 1)
                .foregroundStyle(BadgeChip.foreground(color))
                .padding(.horizontal, 8)
                .background(BadgeChip.background(color), in: Capsule())
        } else {
            Text(suggestion.title)
                .font(.body)
                .lineLimit(isStacked ? nil : 1)
                .foregroundStyle(text)
        }
    }
}
#endif
