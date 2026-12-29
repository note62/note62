import SharedUI
import SwiftUI

/// The Note62 License (`LICENSE`), then the licenses of the works the app bundles (Lucide icons, C4-PlantUML),
/// from `THIRD_PARTY_NOTICES.md`.
struct LicensesPage: View {
    @Environment(\.themePalette) private var palette

    var body: some View {
        ScrollView {
            if let text = ThirdPartyNotices.fullText() {
                Text(verbatim: ThirdPartyNotices.reflowed(text))
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            } else {
                Text("The license texts are missing from this build.")
                    .foregroundStyle(palette.muted)
                    .padding()
            }
        }
        .settingsPage("Licenses")
    }
}
