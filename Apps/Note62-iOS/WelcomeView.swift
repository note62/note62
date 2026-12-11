import SharedUI
import SwiftUI

/// First launch (or no vault open): open an existing folder or create a new vault.
struct WelcomeView: View {
    let model: AppModel
    @Environment(\.chooseFolder) private var chooseFolder
    @Environment(\.themePalette) private var palette

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "note.text")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                VStack(spacing: 6) {
                    Text("Welcome to Note62")
                        .font(.largeTitle.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text("Your notes are plain Markdown files in a folder you choose.")
                        .foregroundStyle(palette.muted)
                        .multilineTextAlignment(.center)
                }
                VStack(spacing: 10) {
                    Button("Open Existing Folder…") { chooseFolder(create: false) }
                        .buttonStyle(.borderedProminent)
                    Button("Create New Vault…") { chooseFolder(create: true) }
                        .buttonStyle(.bordered)
                }
                .controlSize(.large)
                if !model.recents.isEmpty {
                    recentVaults
                }
            }
            .padding(32)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(palette.background)
    }

    private var recentVaults: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Vaults")
                .font(.headline)
            ForEach(model.recents.prefix(6)) { recent in
                Button {
                    Task { await model.open(recent: recent) }
                } label: {
                    Label(recent.name, systemImage: "folder")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                }
                .contextMenu {
                    Button("Remove from List", role: .destructive) { model.forget(recent) }
                }
            }
        }
        .padding(.top, 12)
    }
}
