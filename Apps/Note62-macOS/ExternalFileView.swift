import AppKit
import EditorKit
import SharedUI
import SwiftUI
import ThemeKit

/// The card of a file from outside the vault (docs/09): a bar with the name and the view mode, the strip "The file
/// is not in the vault" with the copy, and the text read-only in the editor and the preview of a note.
struct ExternalFileView: View {
    let session: VaultSession
    let card: ExternalFileCard
    @Binding var mode: ViewMode
    let host: PreviewHost
    let configuration: (ActiveTheme) -> EditorConfiguration
    @Environment(\.windowPalettes) private var palettes
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var chrome: ChromePalette { palettes.palette(for: .noteBar(session.columnContent)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                AppIconView(.file, size: 13).foregroundStyle(chrome.muted)
                Text(card.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(chrome.text)
                Spacer(minLength: 8)
                ViewModeSwitch(mode: $mode)
            }
            .padding(.horizontal, 12)
            .frame(height: NoteBarView.height)
            .background(chrome.areaBackground)
            .environment(\.chrome, chrome)
            ExternalFileStrip(
                session: session, card: card, palette: ThemePalette(appearance.surface(colorScheme, contrast)))
            NoteWorkspace(session: session, note: card.note, mode: mode, host: host, configuration: configuration)
                .id(card.id)
                .focusedSceneValue(\.editorFind, NoteWorkspace.searchable(card.note.editor.find, covered: false))
        }
        // Every card gets it, also the one that replaces a card shown (the view stays, the card changes).
        .task(id: card.id) { card.requestFolderAccess = Self.askForFolder }
    }
    /// The sandbox opens the file Finder handed over, not its folder: the user allows the folder, so the images and files
    /// the note refers to are copied with it. Answers the folder, or `nil` when the user cancels.
    @MainActor
    static func askForFolder(_ folder: URL) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.message = String(
            localized: "Allow Note62 to read the folder of the note, so the files it refers to are copied with it.")
        panel.prompt = String(localized: "Allow")
        return panel.runModal() == .OK ? panel.url : nil
    }
}
