#if os(macOS)
import SwiftUI

/// A choice of one of a few values as a segmented control in the style of the app, like the switch of the view mode
/// (a rounded track, the selected segment lifted from it): the colors come from the theme, no system blue. The Mac app
/// uses it as `AppSegmentedControl`.
public struct SegmentedChoice<Value: Hashable>: View {
    private let options: [(value: Value, title: Text)]
    @Binding private var selection: Value
    private let palette: ThemePalette
    @Environment(\.isEnabled) private var isEnabled

    public init(options: [(value: Value, title: Text)], selection: Binding<Value>, palette: ThemePalette) {
        self.options = options
        _selection = selection
        self.palette = palette
    }

    public var body: some View {
        let colors = palette.segments
        HStack(spacing: 1) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let isSelected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    option.title
                        .font(palette.font(12, isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? colors.selectedLabel : colors.label)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(minWidth: 56, minHeight: 22)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(colors.selected)
                                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(colors.track))
        .opacity(isEnabled ? 1 : 0.5)
        .fixedSize()
        .accessibilityElement(children: .contain)
    }
}
#endif
