import IconKit
import IconKitUI
import SharedUI
import SwiftUI

/// The one icon button of the app (docs/09, "Ovládací prvky"): an icon from `AppIcon` in a square frame that is the
/// whole hit area. The help text and the accessibility label are one required parameter, so neither can be left out.
/// The colors come from the theme: muted, the accent when the button is on.
struct AppIconButton: View {
    enum Size {
        /// The icon button of a bar, a panel header or a row: 28 × 28 pt.
        case regular
        /// The small "remove" (×) of a chip: 16 × 16 pt.
        case small

        var frame: CGFloat {
            switch self {
            case .regular: 28
            case .small: 16
            }
        }

        var iconSize: CGFloat {
            switch self {
            case .regular: 15.5
            case .small: 10
            }
        }
    }

    let icon: AppIcon
    let label: LocalizedStringKey
    let size: Size
    let isOn: Bool
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    init(
        _ icon: AppIcon, label: LocalizedStringKey, size: Size = .regular, isOn: Bool = false,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.label = label
        self.size = size
        self.isOn = isOn
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            AppIconView(icon, size: size.iconSize)
                .frame(width: size.frame, height: size.frame)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isOn ? chrome.accent : chrome.muted)
        .help(label)
        .accessibilityLabel(Text(label))
    }
}
