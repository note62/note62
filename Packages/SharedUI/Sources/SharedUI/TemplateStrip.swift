import IconKit
import IconKitUI
import SwiftUI
import ThemeKit

/// The small label over an open template (#1535), so that it is not mistaken for a note. Like the other strips it is
/// only in the app: nothing of it is in the file, a copy, a print or an export.
struct TemplateStrip: View {
    let session: VaultSession
    let note: OpenNote
    let palette: ThemePalette

    var body: some View {
        // A file from outside the vault is no template, whatever its path is.
        if session.externalFile == nil, session.showsTemplateLabel(on: note.path) {
            HStack(spacing: 6) {
                AppIconView(.template, size: 12).accessibilityHidden(true)
                Text("Template")
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(palette.chrome)
            .overlay(alignment: .bottom) { ThinDivider(palette: palette) }
            .accessibilityElement(children: .combine)
        }
    }
}
