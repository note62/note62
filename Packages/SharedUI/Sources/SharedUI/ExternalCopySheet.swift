import SwiftUI
import VaultKit

/// The dialog of "Copy to…" (docs/09): the vault (from the list of vaults, this one first) and the folder in it
/// (the folder selected in the tree, else the root). A vault that no window has open offers its root only, the
/// folders of it are not known before it is open.
struct ExternalCopySheet: View {
    let session: VaultSession
    let card: ExternalFileCard
    let dismiss: () -> Void

    @State private var vaults: [(id: UUID, name: String)] = []
    @State private var vaultID: UUID
    @State private var folder: String

    init(session: VaultSession, card: ExternalFileCard, dismiss: @escaping () -> Void) {
        self.session = session
        self.card = card
        self.dismiss = dismiss
        _vaultID = State(initialValue: session.vault.id)
        _folder = State(initialValue: session.defaultCopyFolder)
    }

    private var targetSession: VaultSession? {
        NoteLinkOpener.shared.openSession(forVault: vaultID, preferring: session)
    }

    private var folders: [(path: String, depth: Int)] {
        targetSession?.copyTargetFolders ?? [("", 0)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Copy to…").font(.headline)
            Picker("Vault", selection: $vaultID) {
                ForEach(vaults, id: \.id) { Text($0.name).tag($0.id) }
            }
            Picker("Folder", selection: $folder) {
                ForEach(folders, id: \.path) { entry in
                    Text(label(of: entry)).tag(entry.path)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Copy") {
                    let target = (vaultID, folder)
                    dismiss()
                    Task {
                        await NoteLinkOpener.shared.copyExternalFile(
                            card, from: session, toVault: target.0, folder: target.1)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { vaults = NoteLinkOpener.shared.copyTargets(for: session) }
        .onChange(of: vaultID) { _, new in
            // The folder of another vault: the one selected in its tree, else the root.
            folder = NoteLinkOpener.shared.openSession(forVault: new, preferring: session)?.defaultCopyFolder ?? ""
        }
    }

    private func label(of entry: (path: String, depth: Int)) -> String {
        if entry.path.isEmpty { return String(localized: "Vault root") }
        return String(repeating: "\u{2003}", count: entry.depth - 1) + VaultPath.name(of: entry.path)
    }
}
