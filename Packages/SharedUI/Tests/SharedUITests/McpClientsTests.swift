import AgentKit
import Foundation
import MCPKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

private typealias JSONValue = MCPKit.JSONValue

/// Clients with a token of their own, and the server while no window is open (docs/08).
@MainActor
@Suite(.serialized) struct McpClientsTests {
    private let scratch = TestDefaults("note62-mcp-clients")
    private let tokens = InMemoryMcpClientTokenStores()

    private func makeModel(support: TempFolder? = nil) throws -> McpServerModel {
        let probe = LocalMCPServer(token: "probe", port: 0)
        let port = try probe.start()
        probe.stop()
        scratch.defaults.set(Int(port), forKey: McpServerModel.portKey)
        let model = McpServerModel(store: InMemoryMCPTokenStore(), clientStores: tokens, defaults: scratch.defaults)
        model.supportDirectory = support?.url
        return model
    }

    private func send(
        _ model: McpServerModel, _ tool: String, _ arguments: [String: JSONValue], token: String?
    ) async throws -> (status: Int, result: JSONValue?) {
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(model.port)/mcp")))
        request.httpMethod = "POST"
        let message: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": [
                "name": .string(tool), "arguments": .object(arguments),
                "_meta": [
                    "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                    "io.modelcontextprotocol/clientCapabilities": [:],
                ],
            ],
        ]
        request.httpBody = message.serialized()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(try #require(token))", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, JSONValue.parse(data)?["result"])
    }

    private func status(_ model: McpServerModel, _ token: String?) async throws -> Int {
        try await send(model, "list_notes", [:], token: token).status
    }

    // MARK: Clients

    @Test func aClientFollowsTheSwitchAndIsRemovedAlone() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = try makeModel()
        let raycast = try model.addClient(named: "  Raycast\n")
        let other = try model.addClient(named: "Other")
        #expect(raycast.name == "Raycast")
        let token = try #require(model.token(of: raycast))
        #expect(token != model.token(of: other))

        // An agent of the app keeps the server running with the switch off: the clients stay out.
        var http = ACPAgentCapabilities()
        http.mcpHTTP = true
        #expect(!model.acpServers(for: session, capabilities: http).isEmpty)
        model.attach(session: session, owner: folder)
        #expect(try await status(model, token) == 401)
        model.setEnabled(true)
        #expect(try await status(model, token) == 200)
        #expect(try await status(model, model.token) == 200)

        // A new shared token does not touch them.
        model.regenerateToken()
        #expect(try await status(model, token) == 200)

        try model.regenerateToken(of: raycast)
        let fresh = model.token(of: raycast)
        #expect(try await status(model, token) == 401)
        #expect(try await status(model, fresh) == 200)

        model.removeClient(raycast)
        #expect(try await status(model, fresh) == 401)
        #expect(try await status(model, model.token(of: other)) == 200)
        #expect(try await status(model, model.token) == 200)
        #expect(try tokens.store(for: raycast.id).token() == nil)

        // Nobody is left (the new shared token ended the one of the agent), so the port closes.
        model.setEnabled(false)
        await #expect(throws: URLError.self) { _ = try await status(model, model.token(of: other)) }
    }

    @Test func theNamesSurviveARestartAndTheTokensAreOnlyInTheStore() throws {
        let model = try makeModel()
        let client = try model.addClient(named: "Raycast")
        let token = try #require(model.token(of: client))
        for (_, value) in scratch.defaults.dictionaryRepresentation() {
            let text = (value as? Data).map { String(bytes: $0, encoding: .utf8) ?? "" } ?? "\(value)"
            #expect(!text.contains(token))
        }
        let again = McpServerModel(store: InMemoryMCPTokenStore(), clientStores: tokens, defaults: scratch.defaults)
        #expect(again.clients == [client])
        again.setEnabled(true)
        defer { again.setEnabled(false) }
        #expect(again.token(of: client) == token)
    }

    @Test func thePermissionForJournalsIsOffUntilItIsAllowedAndIsKept() throws {
        // Stored before there was the permission.
        let old = "[{\"id\":\"\(UUID().uuidString)\",\"name\":\"Old\"}]"
        scratch.defaults.set(Data(old.utf8), forKey: McpServerModel.clientsKey)
        let model = try makeModel()
        #expect(model.clients.map(\.name) == ["Old"])
        let raycast = try model.addClient(named: "Raycast")
        try model.addClient(named: "Allowed", mayAddToJournals: true)
        #expect(model.clients.map(\.mayAddToJournals) == [false, false, true])

        let token = model.token(of: raycast)
        model.setMayAddToJournals(true, for: raycast)
        #expect(model.token(of: raycast) == token)
        // The value a view still holds is of the client before the change: it stands for the same client.
        try model.regenerateToken(of: raycast)
        #expect(model.token(of: raycast) != token)
        let again = McpServerModel(store: InMemoryMCPTokenStore(), clientStores: tokens, defaults: scratch.defaults)
        #expect(again.clients.map(\.mayAddToJournals) == [false, true, true])
    }

    /// The switch of a client reaches the tools that write, and nobody else has what it gives.
    @Test func onlyAClientWithThePermissionAddsAnEntryToALockedJournal() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        session.locks.lock()
        let model = try makeModel(support: support)
        let raycast = try model.addClient(named: "Raycast", mayAddToJournals: true)
        let other = try model.addClient(named: "Other")
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: folder)
        var http = ACPAgentCapabilities()
        http.mcpHTTP = true
        guard case .http(_, _, let headers)? = model.acpServers(for: session, capabilities: http).first else {
            Issue.record("the agent got no server")
            return
        }
        let agent = headers["Authorization"]?.replacing("Bearer ", with: "")
        func add(to journal: String, _ token: String?) async throws -> JSONValue? {
            let arguments: [String: JSONValue] = [
                "journal": .string(JournalStore.identifier(for: journal)), "text": .string(secret),
                "date": "2026-12-29",
            ]
            return try await send(model, "add_journal_entry", arguments, token: token).result
        }

        let added = try #require(await add(to: "Diary", model.token(of: raycast)))
        #expect(added["isError"]?.boolValue != true, "\(added)")
        #expect(added["structuredContent"]?["state"]?.stringValue == "locked")
        let answer = try #require(String(bytes: added.serialized(), encoding: .utf8))
        for told in ["path", "link", "2026-12-29 2", Vault.lockedSuffix, secret] { #expect(!answer.contains(told)) }
        let entry = try Data(contentsOf: folder.url.appendingPathComponent("Diary/2026-12-29 2.md.n62lock"))
        #expect(entry.starts(with: Data("N62LOCK ".utf8)) && entry.range(of: Data(secret.utf8)) == nil)
        #expect(session.locks.state == .locked)

        // For everybody else, and for the client once the switch is off, the journal does not exist.
        let before = try everything(folder)
        model.setMayAddToJournals(false, for: raycast)
        for token in [model.token(of: raycast), model.token(of: other), model.token, agent] {
            let refused = try #require(await add(to: "Diary", token))
            #expect(refused["isError"]?.boolValue == true)
            #expect(try await add(to: "Nowhere", token) == refused)
        }
        #expect(try everything(folder) == before)
    }

    @Test func aNameIsNeededAndIsUsedOnce() throws {
        let model = try makeModel()
        try model.addClient(named: "Raycast")
        for (name, problem) in [
            (" \n", McpClientError.emptyName), ("raycast", .nameTaken), ("mcp-client", .nameTaken),
            ("App-Agent", .nameTaken),
        ] {
            #expect(throws: problem) { try model.addClient(named: name) }
        }
        #expect(model.clients.map(\.name) == ["Raycast"])
    }

    @Test func theWriteOfAClientHasItsNameInTheHistoryAndTheLog() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = try makeModel(support: support)
        let client = try model.addClient(named: "Raycast")
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: folder)
        let done = try await send(
            model, "append_to_note", ["path": "A.md", "text": "synthetic"], token: model.token(of: client))
        #expect(done.result?["isError"]?.boolValue != true)

        let directory = VaultSupportFolders.history(applicationSupport: support.url, vaultID: session.vault.id)
        let history = NoteHistoryModel(path: "A.md", currentText: "", historyDirectory: directory)
        await history.load()
        #expect(history.shownEntries.first?.detail.contains("Raycast") == true)
        let log = VaultSupportFolders.root(applicationSupport: support.url, vaultID: session.vault.id)
            .appendingPathComponent("mcp-audit.log")
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.contains("\"token\":\"Raycast\"") && !text.contains("n62_"))

        // The text a client replaced is forgotten with a lock, like the one an agent replaced.
        try await AgentVaultHistory(directory: directory).forgetAgentVersionsOrThrow(of: ["A.md"])
        #expect(try await AgentVaultHistory(directory: directory).versions(of: "A.md").isEmpty)
    }

    // MARK: Without a window

    /// Windows and the vault without one share the store of the vaults, as in the app.
    @MainActor private final class Host {
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let indexes: TempFolder
        var windows: [AppModel] = []
        lazy var standalone = makeWindow()

        init() throws { indexes = try TempFolder() }

        func makeWindow() -> AppModel {
            // The folder of an index belongs to one vault.
            let index = indexes.url.appendingPathComponent(UUID().uuidString)
            return AppModel(
                store: store, bookmarks: bookmarks.service,
                welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
                watcherBackend: .polling(interval: 0.1), indexLocation: .directory(index))
        }

        func withoutWindow() async -> AppModel? {
            guard windows.isEmpty else { return nil }
            await standalone.restoreLastVault(start: .restoreTabs)
            return standalone
        }

        func openWindow(_ folder: TempFolder, on model: McpServerModel) async -> AppModel {
            let window = makeWindow()
            windows.append(window)
            await window.open(folder: folder.url)
            await window.session?.waitForIndex()
            model.attach(session: window.session, owner: window)
            return window
        }

        func close(_ window: AppModel, on model: McpServerModel) {
            window.shutdown()
            model.detach(owner: window)
            windows.removeAll { $0 === window }
        }
    }

    @Test func withoutAWindowTheVaultOpenedLastIsServed() async throws {
        let (first, last) = (try TempFolder(), try TempFolder())
        try first.write("First.md", "# First\n")
        try last.write("Last.md", "# Last\n")
        let (host, model) = (try Host(), try makeModel())
        defer { host.standalone.shutdown() }
        model.modelWithoutWindow = { await host.withoutWindow() }
        let client = try model.addClient(named: "Raycast")
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let token = model.token(of: client)

        let one = await host.openWindow(first, on: model)
        let two = await host.openWindow(last, on: model)
        host.close(two, on: model)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.servedVaultName == nil, "a window is still open")
        host.close(one, on: model)
        #expect(await eventually { model.servedVaultName == last.url.lastPathComponent })
        let read = try await send(model, "read_note", ["path": "Last.md"], token: token)
        #expect(read.status == 200 && read.result?["isError"]?.boolValue != true)

        // A window takes over at once, also one that is not in front, and one without a vault ends it.
        let session = try await makeIndexedSession(first)
        defer { session.stop() }
        model.attach(session: session, owner: first, isForeground: false)
        #expect(model.servedVaultName == first.url.lastPathComponent)
        model.detach(owner: first)
        #expect(await eventually { model.servedVaultName == last.url.lastPathComponent })
        model.attach(session: nil, owner: first)
        #expect(model.servedVaultName == nil)
        #expect(try await status(model, token) == 503)
    }

    @Test func aVaultTheUserClosedIsNotServed() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (host, model) = (try Host(), try makeModel())
        defer { host.standalone.shutdown() }
        model.modelWithoutWindow = { await host.withoutWindow() }
        model.setEnabled(true)
        defer { model.setEnabled(false) }

        let window = await host.openWindow(folder, on: model)
        window.closeVault()
        host.close(window, on: model)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.servedVaultName == nil)
        #expect(try await status(model, model.token) == 503)

        // Served without a window, then its session ends (the folder is gone, the host stops it).
        let again = await host.openWindow(folder, on: model)
        host.close(again, on: model)
        #expect(await eventually { model.servedVaultName != nil })
        host.standalone.closeVault()
        #expect(await eventually { model.servedVaultName == nil })
        #expect(try await status(model, model.token) == 503)
    }

    @Test func nothingIsOpenedWhileTheServerIsOff() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (host, model) = (try Host(), try makeModel())
        defer { host.standalone.shutdown() }
        model.modelWithoutWindow = { await host.withoutWindow() }
        let window = await host.openWindow(folder, on: model)
        host.close(window, on: model)
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.standalone.session == nil)
        // Turned on in the settings while no window is open.
        model.setEnabled(true)
        #expect(await eventually { model.servedVaultName != nil })
        model.setEnabled(false)
        #expect(model.servedVaultName == nil)
    }
}
