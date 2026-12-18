import EditorKit
import IconKit
import IconKitUI
import SharedUI
import SwiftUI
import ThemeKit

/// The card of a file from outside the vault (docs/09): a bar with the notice "The file is not in the vault", the
/// buttons that copy it into the vault and the view mode, and the text read-only in the editor and the preview of a
/// note. The name of the file is in the tab, the full path in the tooltip of the notice.
struct ExternalFileView: View {
    let session: VaultSession
    let card: ExternalFileCard
    @Binding var mode: ViewMode
    let host: PreviewHost
    let configuration: (ActiveTheme) -> EditorConfiguration
    @Environment(\.windowPalettes) private var palettes
    @State private var copying = false

    private var chrome: ChromePalette { palettes.palette(for: .noteBar(session.columnContent)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                AppIconView(.info, size: 13).foregroundStyle(chrome.accent)
                Text("The file is not in the vault")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(chrome.text)
                    .help(card.url.path(percentEncoded: false))
                    .layoutPriority(-1)
                Spacer(minLength: 8)
                if !card.isCopying {
                    ExternalFileBarButton(icon: .inbox, title: "Copy to Inbox") {
                        Task {
                            if case .failure(let failure) = await session.copyExternalFileToInbox() {
                                card.copyFailure = failure
                            }
                        }
                    }
                    ExternalFileBarButton(icon: .folder, title: "Copy to…") { copying = true }
                }
                ViewModeSwitch(mode: $mode)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .frame(height: NoteBarView.height)
            .background(chrome.areaBackground)
            .environment(\.chrome, chrome)
            NoteWorkspace(session: session, note: card.note, mode: mode, host: host, configuration: configuration)
                .id(card.id)
                .focusedSceneValue(\.editorFind, NoteWorkspace.searchable(card.note.editor.find, covered: false))
        }
        .sheet(isPresented: $copying) {
            ExternalCopySheet(session: session, card: card) { copying = false }
                .environment(\.chrome, chrome)
        }
    }
}

/// A button of the bar of the card: an icon and a text in the style of the icon buttons of the note bar.
private struct ExternalFileBarButton: View {
    let icon: AppIcon
    let title: LocalizedStringKey
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                AppIconView(icon, size: 13)
                Text(title).lineLimit(1)
            }
            .foregroundStyle(hovering ? chrome.text : chrome.muted)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? chrome.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
