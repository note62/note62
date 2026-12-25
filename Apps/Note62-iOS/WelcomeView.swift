import SharedUI
import SwiftUI

/// First launch (or no vault open): create a new vault, open a folder elsewhere, or one of the vaults.
struct WelcomeView: View {
    let model: AppModel
    @Environment(\.chooseFolder) private var chooseFolder
    @Environment(\.themePalette) private var palette

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                AppIconView(.welcome, size: 57)
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                VStack(spacing: 6) {
                    Text("Welcome to Note62")
                        .font(.largeTitle.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text("Your notes are plain Markdown files.")
                        .foregroundStyle(palette.muted)
                        .multilineTextAlignment(.center)
                }
                VStack(spacing: 10) {
                    Button("Create New Vault…") { chooseFolder(create: true) }
                        .buttonStyle(.borderedProminent)
                    Button("Connect a Vault from a Server…") { chooseFolder.connectServer() }
                        .buttonStyle(.bordered)
                    Button("Open Folder…") { chooseFolder(create: false) }
                        .buttonStyle(.bordered)
                }
                .controlSize(.large)
                if !shownRecents.isEmpty || !model.unlistedVaults.isEmpty {
                    vaults
                }
            }
            .padding(32)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(palette.background)
        // The Files app may have changed Documents meanwhile.
        .onAppear { model.refreshRecents() }
    }

    /// The last six vaults from elsewhere, and every vault of Documents: the list is the only way to those.
    private var shownRecents: [RecentVault] {
        model.listedRecents.enumerated()
            .filter { $0.offset < 6 || model.isInContainer($0.element) }
            .map(\.element)
    }

    private var vaults: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Vaults")
                .font(.headline)
            ForEach(shownRecents) { recent in
                let row = vaultButton(recent.name) { await model.open(recent: recent) }
                // A vault of Documents would come back: it is deleted in the Files app.
                if model.isInContainer(recent) {
                    row
                } else {
                    row.contextMenu {
                        Button("Remove from List", role: .destructive) { model.forget(recent) }
                    }
                }
            }
            ForEach(model.unlistedVaults, id: \.self) { folder in
                vaultButton(folder.lastPathComponent) { await model.open(folder: folder) }
            }
        }
        .padding(.top, 12)
    }

    private func vaultButton(_ name: String, open: @escaping () async -> Void) -> some View {
        Button {
            Task { await open() }
        } label: {
            Label(name, icon: .folder)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        }
    }
}
