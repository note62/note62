import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The CSS snippets of the open vault (docs/09, "Vzhled"; docs/14): a switch for each `.css` file of
/// `.note62/snippets/`, off for a snippet that is new. The switches belong to the vault and to this Mac.
struct SnippetsSection: View {
    @Environment(\.chrome) private var chrome
    @Environment(ActiveSync.self) private var activeSync

    var body: some View {
        SettingsBox("CSS Snippets") {
            if let session = activeSync.session {
                content(session)
            } else {
                Text("Open a vault to use its CSS snippets.")
                    .font(chrome.font(12))
                    .foregroundStyle(chrome.muted)
                    .padding(14)
            }
        }
    }

    @ViewBuilder private func content(_ session: VaultSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CSS snippets hint")
                .font(chrome.font(11))
                .foregroundStyle(chrome.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Open Snippets Folder") {
                    if let folder = session.snippetsFolder() { NSWorkspace.shared.open(folder) }
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Reload") { session.refreshSnippets() }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        }
        .padding(14)
        if session.snippetStates.isEmpty {
            SettingsBoxDivider()
            Text("No snippets in this vault.")
                .font(chrome.font(12))
                .foregroundStyle(chrome.muted)
                .padding(14)
        }
        ForEach(session.snippetStates) { state in
            SettingsBoxDivider()
            row(state, session: session)
        }
    }

    private func row(_ state: CSSSnippets.State, session: VaultSession) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: state.snippet.name).font(chrome.font(13, .semibold)).foregroundStyle(chrome.text)
                if let rejection = state.rejection {
                    Text(rejection.message)
                        .font(chrome.font(11))
                        .foregroundStyle(chrome.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(
                isOn: Binding(
                    get: { state.isEnabled },
                    set: { session.setSnippet(state.snippet.name, enabled: $0) })
            ) {
                Text(verbatim: state.snippet.name)
            }
            .labelsHidden()
            .toggleStyle(.switch)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

extension SnippetRejection {
    /// The short reason next to the switch.
    var message: LocalizedStringKey {
        switch self {
        case .tooLarge: "Not applied: the file is larger than 128 KB."
        case .totalTooLarge: "Not applied: the snippets that are on together would be larger than 256 KB."
        case .closesStyle: "Not applied: the text contains “</style”."
        case .unreadable: "Not applied: the file is not UTF-8 text or cannot be read."
        }
    }
}
