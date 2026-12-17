import IconKit
import IconKitUI
import SwiftUI

/// A strip above the note with a message, an optional detail and buttons (docs/09): the conflict markers of Git in
/// the open note, the notice about Git and synchronization. It uses the colors of the surface of the note.
struct NoticeStrip: View {
    enum Tone { case warning, info }

    struct Action {
        let title: LocalizedStringKey
        let perform: () -> Void
    }

    let tone: Tone
    let message: LocalizedStringKey
    var detail: Text?
    let actions: [Action]
    let palette: ThemePalette

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AppIconView(tone == .warning ? .alert : .info)
                .foregroundStyle(tone == .warning ? palette.warning : palette.accent)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(message).fontWeight(.medium).foregroundStyle(palette.text)
                if let detail { detail.foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                Button(action.title, action: action.perform)
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.accentText)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.chrome)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.border).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}
