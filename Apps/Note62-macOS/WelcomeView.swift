import SharedUI
import SwiftUI
import ThemeKit

/// First launch (or no vault open): open an existing folder or create a new vault.
///
/// There is no vault window above this screen, so nothing sets `\.chrome` for it and the controls would take the light
/// fallback palette on a dark window (#975). It works out the palette of the appearance the window really has, the
/// same way the vault window does, and paints the page with it.
struct WelcomeView: View {
    let model: AppModel
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = ChromePalette(appearance.active(colorScheme, contrast))
        WelcomeContent(model: model)
            .environment(\.chrome, palette)
            .systemControlColors(of: palette)
            .background(palette.background)
    }
}

private struct WelcomeContent: View {
    let model: AppModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 20) {
            AppIconView(.welcome, size: 57)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Welcome to Note62")
                    .font(.largeTitle.weight(.semibold))
                Text("Your notes are plain Markdown files in a folder you choose.")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button("Open Existing Folder…") { VaultActions.openExistingFolder(in: model) }
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                Button("Create New Vault…") { VaultActions.createNewVault(in: model) }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
            if !model.recents.isEmpty {
                recentVaults
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var recentVaults: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent Vaults")
                .font(.headline)
            ForEach(model.recents.prefix(6)) { recent in
                Button {
                    Task { await model.open(recent: recent) }
                } label: {
                    Label(
                        model.trashedRecents.contains(recent.id)
                            ? String(localized: "\(recent.name) (in the Trash)") : recent.name,
                        icon: .folder
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(AppButtonStyle(.text, palette: chrome))
                .disabled(model.trashedRecents.contains(recent.id))
                .help(model.displayPath(of: recent) ?? "")
                .contextMenu {
                    Button("Show in Finder") { VaultActions.showInFinder(model.existingFolder(of: recent)) }
                        .disabled(model.existingFolder(of: recent) == nil)
                    Button("Remove from List") { model.forget(recent) }
                }
            }
        }
        .frame(width: 320, alignment: .leading)
        .padding(.top, 8)
        .task { await model.refreshTrashedRecents() }
    }
}
