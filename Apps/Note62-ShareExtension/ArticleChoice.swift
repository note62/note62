import SwiftUI
import ThemeKit

/// What of a page with an article is saved: the whole article or only the link (docs/10, #1560).
struct ArticleChoice: View {
    @Binding var savesArticle: Bool
    let palette: SharePalette

    var body: some View {
        HStack(spacing: 8) {
            choice(Text("Whole Article"), true)
            choice(Text("Link Only"), false)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("What to Save"))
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
}
