import SharedUI
import SwiftUI
import ThemeKit

/// A choice of one of a few values as a segmented control in the style of the app, like the switch of the view mode
/// (a rounded track, the selected segment lifted from it): the colors come from the theme, no system blue.
struct AppSegmentedControl<Value: Hashable>: View {
    let options: [(value: Value, title: Text)]
    @Binding var selection: Value
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 1) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let isSelected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    option.title
                        .font(chrome.font(12, isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? chrome.text : chrome.muted)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(minWidth: 56, minHeight: 22)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(chrome.background)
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
        .background(RoundedRectangle(cornerRadius: 8).fill(chrome.control))
        .opacity(isEnabled ? 1 : 0.5)
        .fixedSize()
        .accessibilityElement(children: .contain)
    }
}

/// A choice from a list as a button with a menu in the one style of the app (`AppButtonStyle`), instead of the
/// system pop-up button.
struct AppPopup<Value: Hashable>: View {
    let options: [(value: Value, title: Text)]
    @Binding var selection: Value
    @Environment(\.chrome) private var chrome

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label {
                            option.title
                        } icon: {
                            // A native menu draws only a plain image in the icon of a label.
                            AppIcon.check.labelImage
                        }
                    } else {
                        option.title
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                (options.first { $0.value == selection }?.title ?? Text("")).lineLimit(1)
                AppIconView(.chevronsUpDown, size: 9)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        .fixedSize()
    }
}
