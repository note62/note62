import SwiftUI
import ThemeKit

/// What of a page with an article is saved: the whole article or only the link (docs/10, #1560). On the Mac it is
/// drawn like the segmented control of the app (`SegmentedChoice` in `SharedUI`, on which the extension does not
/// depend, #869); on the iPhone these are two buttons.
struct ArticleChoice: View {
    @Binding var savesArticle: Bool
    let palette: SharePalette

    var body: some View {
        options
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("What to Save"))
    }

    #if os(macOS)
    private var options: some View {
        HStack(spacing: 1) {
            segment(Text("Whole Article"), true)
            segment(Text("Link Only"), false)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(palette.control))
        .fixedSize()
    }

    private func segment(_ title: Text, _ value: Bool) -> some View {
        let isSelected = savesArticle == value
        return Button {
            savesArticle = value
        } label: {
            title
                .font(palette.font(12, isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? palette.text : palette.muted)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minWidth: 56, minHeight: 22)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(palette.background)
                            .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    #else
    private var options: some View {
        HStack(spacing: 8) {
            choice(Text("Whole Article"), true)
            choice(Text("Link Only"), false)
            Spacer(minLength: 0)
        }
    }

    private func choice(_ title: Text, _ value: Bool) -> some View {
        Button {
            savesArticle = value
        } label: {
            title
        }
        .buttonStyle(AppButtonStyle(savesArticle == value ? .selected : .secondary, colors: palette.buttons))
        .accessibilityAddTraits(savesArticle == value ? .isSelected : [])
    }
    #endif
}
