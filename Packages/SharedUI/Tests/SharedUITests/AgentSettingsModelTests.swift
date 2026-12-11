import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

@MainActor
@Suite struct AgentSettingsModelTests {
    private let account = ClaudeConfiguration().apiKeyAccount

    @Test func startsWithoutAKeyAndWithTheDefaultModel() async {
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        #expect(model.keyState == .unknown)
        await model.refreshKey()
        #expect(model.keyState == .missing)
        #expect(model.settings.model == ClaudeConfiguration.defaultModel)
        #expect(model.settings.excludedFolders.isEmpty)
    }

    @Test func theKeyGoesToTheSecretStoreAndNeverIntoTheSettings() async throws {
        let secrets = InMemorySecretStore()
        let store = MemoryAgentSettingsStore()
        let model = AgentSettingsModel(store: store, secrets: secrets)
        #expect(await model.saveKey("  sk-ant-secret-value\n"))
        #expect(model.keyState == .stored)
        #expect(try await secrets.secret(for: account) == "sk-ant-secret-value")

        model.setModel("claude-opus-5-5")
        model.addExcludedFolder("Personal")
        let saved = try JSONEncoder().encode(store.load())
        #expect(String(bytes: saved, encoding: .utf8)?.contains("sk-ant") == false)

        await model.removeKey()
        #expect(model.keyState == .missing)
        #expect(try await secrets.secret(for: account) == nil)
    }

    @Test func anEmptyKeyChangesNothing() async throws {
        let secrets = InMemorySecretStore([account: "sk-ant-old"])
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: secrets)
        #expect(await !model.saveKey("  \n"))
        #expect(try await secrets.secret(for: account) == "sk-ant-old")
    }

    @Test func aFailingSecretStoreIsReportedWithoutTheKey() async {
        struct Failing: SecretStore {
            func secret(for account: String) async throws -> String? { throw AgentError.secretStore("denied") }
            func setSecret(_ value: String, for account: String) async throws {
                throw AgentError.secretStore("denied")
            }
            func removeSecret(for account: String) async throws { throw AgentError.secretStore("denied") }
        }
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: Failing())
        await model.refreshKey()
        #expect(model.keyState == .unavailable("Secret store error: denied"))
        #expect(await !model.saveKey("sk-ant-x"))
        guard case .unavailable(let message) = model.keyState else {
            Issue.record("expected unavailable")
            return
        }
        #expect(!message.contains("sk-ant-x"))
    }

    @Test func theModelFallsBackToTheDefaultWhenEmpty() {
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        model.setModel(" claude-haiku-5-5 ")
        #expect(model.settings.model == "claude-haiku-5-5")
        model.setModel("   ")
        #expect(model.settings.model == ClaudeConfiguration.defaultModel)
    }

    @Test func modelIDsGetReadableNames() {
        #expect(AgentSettingsModel.displayName(ofModel: "claude-sonnet-5-5") == "Claude Sonnet 5.5")
        #expect(AgentSettingsModel.displayName(ofModel: "claude-fable-5-2") == "Claude Fable 5.2")
        #expect(AgentSettingsModel.displayName(ofModel: "claude-haiku-4-5-20251001") == "claude-haiku-4-5-20251001")
        #expect(AgentSettingsModel.displayName(ofModel: "llama3") == "llama3")
        #expect(AgentSettingsModel.displayName(ofModel: "claude-sonnet") == "claude-sonnet")
    }

    @Test func excludedFoldersAreNormalizedAndUnique() {
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        #expect(model.addExcludedFolder("/Personal/"))
        #expect(!model.addExcludedFolder("Personal"))
        #expect(model.addExcludedFolder("Work//Clients"))
        #expect(!model.addExcludedFolder(""))
        #expect(!model.addExcludedFolder("../Outside"))
        #expect(!model.addExcludedFolder("a/./b"))
        #expect(model.settings.excludedFolders == ["Personal", "Work/Clients"])
        model.removeExcludedFolder("Personal")
        #expect(model.settings.excludedFolders == ["Work/Clients"])
    }

    @Test func theSettingsAreRemembered() {
        let store = MemoryAgentSettingsStore()
        let first = AgentSettingsModel(store: store, secrets: InMemorySecretStore())
        first.setModel("claude-opus-5-5")
        first.addExcludedFolder("Personal")
        let second = AgentSettingsModel(store: store, secrets: InMemorySecretStore())
        #expect(second.settings.model == "claude-opus-5-5")
        #expect(second.settings.excludedFolders == ["Personal"])
    }

    @Test func userDefaultsStoreRoundTripsAndToleratesBrokenData() throws {
        let suite = "note62-agent-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsAgentSettingsStore(defaults: defaults)
        #expect(store.load() == AgentSettings())
        var settings = AgentSettings()
        settings.model = "claude-haiku-5-5"
        settings.excludedFolders = ["Personal"]
        store.save(settings)
        #expect(store.load() == settings)
        defaults.set(Data("{broken".utf8), forKey: "agentSettings")
        #expect(store.load() == AgentSettings())
        defaults.set(Data(#"{"model":5}"#.utf8), forKey: "agentSettings")
        #expect(store.load() == AgentSettings())
    }
}

@Suite struct ProposalDiffSummaryTests {
    private func lines(_ kinds: [(DiffKind, String)]) -> [DiffLine] {
        kinds.map { DiffLine(kind: $0.0, text: $0.1) }
    }

    @Test func foldsTheUnchangedStretchesAroundTheChange() {
        var diff = lines((1...10).map { (.same, "a\($0)") })
        diff += lines([(.removed, "old"), (.added, "new")])
        diff += lines((1...10).map { (.same, "b\($0)") })
        let summary = ProposalDiffSummary(diff, context: 2)
        #expect(summary.added == 1)
        #expect(summary.removed == 1)
        #expect(summary.omitted == 0)
        let kinds = summary.rows.map { row -> String in
            switch row {
            case .line(_, let line): "\(line.kind):\(line.text)"
            case .gap(_, let count): "gap \(count)"
            }
        }
        #expect(
            kinds == [
                "gap 8", "same:a9", "same:a10", "removed:old", "added:new", "same:b1", "same:b2", "gap 8",
            ])
    }

    @Test func limitsTheRowsOfALongChange() {
        let diff = lines((1...100).map { (.added, "line \($0)") })
        let summary = ProposalDiffSummary(diff, maxRows: 10)
        #expect(summary.rows.count == 10)
        #expect(summary.omitted == 90)
        #expect(summary.added == 100)
    }

    @Test func theExpandedCardShowsEveryChangedLine() {
        // "Show all" of the card: nothing of what the user approves stays hidden.
        let diff = lines((1...100).map { (.added, "line \($0)") })
        let summary = ProposalDiffSummary(diff, maxRows: .max)
        #expect(summary.rows.count == 100)
        #expect(summary.omitted == 0)
    }

    @Test func anEmptyDiffHasNoRows() {
        let summary = ProposalDiffSummary([])
        #expect(summary.rows.isEmpty)
        #expect(summary.added == 0 && summary.removed == 0)
    }
}
