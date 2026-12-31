import SharedUI
import SwiftUI
import ThemeKit

/// The "Licenses" window, opened from the About window: the Note62 License, then the licenses of the works the app
/// bundles (Lucide icons, C4-PlantUML), from `THIRD_PARTY_NOTICES.md`.
struct LicensesWindowView: View {
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var chrome: ChromePalette { ChromePalette(appearance.active(colorScheme, contrast)) }

    var body: some View {
        ScrollView {
            if let text = ThirdPartyNotices.fullText() {
                Text(verbatim: text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(chrome.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            } else {
                Text("The license texts are missing from this build.")
                    .font(chrome.font(12, .regular))
                    .foregroundStyle(chrome.muted)
                    .padding(20)
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        .background(chrome.background)
        .environment(\.chrome, chrome)
        .preferredColorScheme(appearance.preferredColorScheme)
        .appIconLines(of: appearance.active(colorScheme, contrast), contrast)
    }
}
