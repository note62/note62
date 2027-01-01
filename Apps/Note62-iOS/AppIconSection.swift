import SharedUI
import SwiftUI
import ThemeKit
import UIKit

extension UIApplication: @retroactive AppIconSystem {}

/// The icon of the app in Settings › Appearance (#1314): a card with a preview for every style of the Mac, the
/// playful ones (#1715) in a group of their own. A tap changes the icon at once and the system says so with a message of its own.
struct AppIconSection: View {
    @Environment(\.themePalette) private var palette
    @State private var model = AppIconModel(system: UIApplication.shared)
    @ScaledMetric private var iconSize: CGFloat = 60

    var body: some View {
        if model.isAvailable {
            Section {
                // One row: both grids stay loaded with the alert and the refresh, however far the page is scrolled.
                VStack(alignment: .leading, spacing: 12) {
                    grid(DockIconStyle.gridOrder)
                    Text("Playful")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.muted)
                        .accessibilityAddTraits(.isHeader)
                    grid(DockIconStyle.playfulOrder)
                }
                .padding(.vertical, 4)
            } header: {
                Text("App Icon")
            }
            .onAppear { model.refresh() }
            .alert("The icon could not be changed", isPresented: $model.changeFailed) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private func grid(_ styles: [DockIconStyle]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: iconSize + 16), spacing: 12)], spacing: 12) {
            ForEach(styles, id: \.self) { style in card(style) }
        }
    }

    private func card(_ style: DockIconStyle) -> some View {
        let isSelected = model.selected == style
        // The corners of the mask of the system, about 22.5 % of the side.
        let shape = RoundedRectangle(cornerRadius: iconSize * 0.225, style: .continuous)
        return Button {
            Task { await model.choose(style) }
        } label: {
            Image(style.iconPreviewName)
                .resizable()
                .frame(width: iconSize, height: iconSize)
                .clipShape(shape)
                .overlay(shape.strokeBorder(palette.border, lineWidth: 1))
                .padding(4)
                .overlay(
                    RoundedRectangle(cornerRadius: iconSize * 0.225 + 4, style: .continuous)
                        .strokeBorder(isSelected ? palette.accent : .clear, lineWidth: 2)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
