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
    /// A group of the menu: a heading (none for a plain list) and its options.
    struct Section {
        var title: Text?
        var options: [(value: Value, title: Text)]
    }

    let sections: [Section]
    @Binding var selection: Value
    /// The title of the button; the title of the selected option when `nil`.
    var label: Text?
    var kind: AppButtonStyle.Kind = .secondary
    /// Whether the button keeps the width of its title; `false` lets the title truncate where space is short.
    var fixedWidth = true
    @Environment(\.chrome) private var chrome

    init(options: [(value: Value, title: Text)], selection: Binding<Value>) {
        sections = [Section(title: nil, options: options)]
        _selection = selection
    }

    /// A menu in groups with headings (the agent picker of the panel header).
    init(
        sections: [Section], selection: Binding<Value>, label: Text? = nil, kind: AppButtonStyle.Kind = .secondary,
        fixedWidth: Bool = true
    ) {
        self.sections = sections
        _selection = selection
        self.label = label
        self.kind = kind
        self.fixedWidth = fixedWidth
    }

    var body: some View {
        Menu {
            ForEach(sections.indices, id: \.self) { index in
                let section = sections[index]
                if let title = section.title {
                    SwiftUI.Section {
                        items(section.options)
                    } header: {
                        title
                    }
                } else {
                    items(section.options)
                }
            }
        } label: {
            HStack(spacing: 6) {
                (label ?? sections.lazy.flatMap(\.options).first { $0.value == selection }?.title ?? Text(""))
                    .lineLimit(1)
                AppIconView(.chevronsUpDown, size: 9)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(AppButtonStyle(kind, palette: chrome))
        .fixedSize(horizontal: fixedWidth, vertical: true)
    }

    private func items(_ options: [(value: Value, title: Text)]) -> some View {
        ForEach(options.indices, id: \.self) { index in
            let option = options[index]
            // A toggle gets the check of the system, in the column all the items share.
            Toggle(isOn: Binding(get: { option.value == selection }, set: { _ in selection = option.value })) {
                option.title
            }
        }
    }
}
