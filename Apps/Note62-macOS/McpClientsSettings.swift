import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The programs with a token of their own (docs/08, "Clients with a token of their own"): add, show and copy the token,
/// make a new one, remove. The logic is in `McpClients.swift` of SharedUI.
struct McpClientsSection: View {
    @Environment(McpServerModel.self) private var mcp
    @Environment(\.chrome) private var chrome
    @State private var name = ""
    @State private var mayAddToJournals = false
    @State private var problem: McpClientError?
    /// The client that was just added: its row is open, so the token can be copied.
    @State private var added: UUID?

    var body: some View {
        Section {
            ForEach(mcp.clients) { client in
                McpClientRow(client: client, startsExpanded: client.id == added)
            }
            LabeledContent("Name") {
                TextField("Name", text: $name, prompt: Text(verbatim: "Raycast"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .onSubmit(add)
                Button("Add", action: add)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            McpJournalsToggle(isOn: $mayAddToJournals)
            if let problem { McpClientProblem(problem: problem) }
        } header: {
            Text("Clients with Their Own Token")
        } footer: {
            Text(
                """
                For a program such as Raycast. It reads the same notes as the external agents, nothing more, and \
                can be removed alone. Its name is in the log of changes and in the version history. The tokens are \
                only in the Keychain of this Mac.
                """)
        }
    }

    private func add() {
        do {
            added = try mcp.addClient(named: name, mayAddToJournals: mayAddToJournals).id
            name = ""
            mayAddToJournals = false
            problem = nil
        } catch {
            problem = error
        }
    }
}

/// The permission of one client for journals, with what it means.
private struct McpJournalsToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text("Journals: Names and New Entries")
            Text(
                """
                The program can learn the names of all journals, also of closed and locked ones, and add entries to \
                them, but never read them.
                """)
        }
    }
}

private struct McpClientProblem: View {
    let problem: McpClientError
    @Environment(\.chrome) private var chrome

    var body: some View {
        text.chromeFont(11.5).foregroundStyle(chrome.danger)
    }

    private var text: Text {
        switch problem {
        case .emptyName: Text("Enter a name.")
        case .nameTaken: Text("This name is already used. Choose another one.")
        case .tokenStore(let reason): Text("The token could not be stored in the Keychain: \(reason)")
        }
    }
}

private struct McpClientRow: View {
    let client: McpClient
    @Environment(McpServerModel.self) private var mcp
    @Environment(\.chrome) private var chrome
    @State private var expanded: Bool
    @State private var showsToken = false
    @State private var copied = false
    @State private var confirmsNewToken = false
    @State private var confirmsRemoval = false
    @State private var problem: McpClientError?

    init(client: McpClient, startsExpanded: Bool) {
        self.client = client
        _expanded = State(initialValue: startsExpanded)
    }

    private var token: String? { mcp.token(of: client) }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            LabeledContent("Token") {
                if let token {
                    Text(verbatim: showsToken ? token : McpServerModel.hiddenToken)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                } else {
                    Text("The token cannot be read from the Keychain. Create a new one.")
                        .chromeFont(11.5).foregroundStyle(chrome.danger)
                }
            }
            McpJournalsToggle(
                isOn: Binding(
                    get: { client.mayAddToJournals }, set: { mcp.setMayAddToJournals($0, for: client) }))
            HStack {
                Button(action: copy) {
                    if copied { Text("Copied") } else { Text("Copy Token") }
                }
                .disabled(token == nil)
                Button {
                    showsToken.toggle()
                } label: {
                    if showsToken { Text("Hide Token") } else { Text("Show Token") }
                }
                .disabled(token == nil)
                Spacer()
                Button("New Token…") { confirmsNewToken = true }
                Button("Remove…", role: .destructive) { confirmsRemoval = true }
            }
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            if let problem { McpClientProblem(problem: problem) }
        } label: {
            Text(verbatim: client.name)
        }
        .confirmationDialog("Generate a new token?", isPresented: $confirmsNewToken) {
            Button("Generate", role: .destructive, action: regenerate)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(client.name) stops working until you give it the new token. Other clients are not affected.")
        }
        .confirmationDialog("Remove \(client.name)?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) { mcp.removeClient(client) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its token stops working at once. Other clients are not affected.")
        }
    }

    private func regenerate() {
        do {
            try mcp.regenerateToken(of: client)
            problem = nil
        } catch {
            problem = error
        }
        copied = false
    }

    private func copy() {
        guard let token else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(token, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
