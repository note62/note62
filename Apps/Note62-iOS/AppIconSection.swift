import SharedUI
import SwiftUI
import ThemeKit
import UIKit

extension UIApplication: @retroactive AppIconSystem {}

/// The icon of the app in Settings › Appearance (#1314): a card with a preview for every style of the Mac. A tap
/// changes the icon at once and the system says so with a message of its own.
struct AppIconSection: View {
    @Environment(\.themePalette) private var palette
    @State private var model = AppIconModel(system: UIApplication.shared)
    @ScaledMetric private var iconSize: CGFloat = 60

    var body: some View {
        if model.isAvailable {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: iconSize + 16), spacing: 12)], spacing: 12) {
                    ForEach(DockIconStyle.gridOrder, id: \.self) { style in card(style) }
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
        .accessibilityLabel(Text("\(Text(style.color.title)), \(Text(style.motif.title))"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
