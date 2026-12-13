import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func claudeMeta(_ type: String, _ utilization: Double, resetsAt: Double) -> JSONValue {
    [
        "_claude/rateLimit": [
            "rateLimitType": .string(type), "utilization": .double(utilization), "resetsAt": .double(resetsAt),
        ]
    ]
}

/// The limits of the agent in the panel: an ACP agent and the direct API are played by scripts, the clock is fixed,
/// and nothing asks a real model.
@MainActor
extension AgentPanelACPTests {
    @Test func usageUpdateAndSubscriptionWindowReachThePanel() async throws {
        let setup = try await setup(
            [
                [
                    .text("Hi"),
                    .update(["sessionUpdate": "usage_update", "used": 53000, "size": 200_000]),
                    .update(
                        [
                            "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "!"],
                            "_meta": claudeMeta("five_hour", 0.72, resetsAt: 1_800_003_600),
                        ]),
                ]
            ])
        defer { finish(setup) }
        setup.panel.clock = { t0 }
        #expect(setup.panel.quota == nil)
        #expect(await ask(setup, "Hello"))
        #expect(await eventually { setup.panel.quota?.windows.count == 1 })

        let quota = try #require(setup.panel.quota)
        #expect(quota.context == AgentContextUsage(used: 53000, size: 200_000))
        #expect(quota.windows.first?.kind == .fiveHour)
        #expect(quota.updatedAt == t0)
        let summary = try #require(setup.panel.quotaSummary(at: t0))
        #expect(summary.contextPercent == 27 && summary.primaryWindow?.percent == 72)
    }

    @Test func anAgentThatSaysNothingShowsNothing() async throws {
        let setup = try await setup([[.text("Hi")]])
        defer { finish(setup) }
        setup.panel.clock = { t0 }
        #expect(await ask(setup, "Hello"))
        #expect(setup.panel.quota == nil)
        #expect(setup.panel.quotaSummary(at: t0) == nil)
    }

    @Test func limitsDoNotFollowTheConversationToAnotherAgentOrANewOne() async throws {
        let setup = try await setup(
            [[.update(["sessionUpdate": "usage_update", "used": 10, "size": 100])]])
        defer { finish(setup) }
        setup.panel.clock = { t0 }
        #expect(await ask(setup, "Hello"))
        #expect(await eventually { setup.panel.quota != nil })

        setup.panel.selectBackend(.onDevice)
        #expect(setup.panel.quota == nil)

        setup.panel.selectBackend(.acp("fake"))
        #expect(setup.panel.quota == nil)
    }

    @Test func aNewConversationClearsTheLimits() async throws {
        let setup = try await setup(
            [[.update(["sessionUpdate": "usage_update", "used": 10, "size": 100])]])
        defer { finish(setup) }
        setup.panel.clock = { t0 }
        #expect(await ask(setup, "Hello"))
        #expect(await eventually { setup.panel.quota != nil })
        setup.panel.newConversation()
        #expect(setup.panel.quota == nil)
    }

    @Test func refreshNeverSendsAPrompt() async throws {
        let setup = try await setup(
            [[.update(["sessionUpdate": "usage_update", "used": 10, "size": 100])]])
        defer { finish(setup) }
        setup.panel.clock = { t0 }
        #expect(await ask(setup, "Hello"))
        let prompts = { setup.agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }.count }
        let before = prompts()
        #expect(!setup.panel.canRefreshQuota)
        setup.panel.refreshQuota()
        #expect(prompts() == before)
        #expect(!setup.panel.isRunning)
    }
}

@MainActor
@Suite struct AgentPanelAPIQuotaTests {
    private static let account = "anthropic-api-key"

    struct Rig {
        let folder: TempFolder
        let session: VaultSession
        let provider: ScriptedAgentProvider
        let panel: AgentPanelModel
    }

    private func setup(_ answers: [[ScriptedAgentProvider.Step]]) async throws -> Rig {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(
            store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([Self.account: "sk-ant-test-key"]))
        await settings.refreshKey()
        let provider = ScriptedAgentProvider(answers)
        let panel = AgentPanelModel(
            session: session, settings: settings, providerFactory: { _, _ in provider })
        panel.clock = { t0 }
        return Rig(folder: folder, session: session, provider: provider, panel: panel)
    }

    private func ask(_ panel: AgentPanelModel, _ text: String) async -> Bool {
        panel.draft = text
        panel.send()
        return await eventually { !panel.isRunning }
    }

    @Test func headersOfTheAnswerBecomeLimitsOfTheProvider() async throws {
        let window = AgentLimitWindow(
            kind: .requests, usedFraction: 0.2, limit: 50, remaining: 40, resetsAt: t0.addingTimeInterval(30))
        let rig = try await setup([
            [.text("Hi"), .quota(AgentQuotaUpdate(windows: [window]))]
        ])
        let (panel, provider) = (rig.panel, rig.provider)
        defer {
            panel.shutdown()
            rig.session.stop()
            withExtendedLifetime(rig.folder) {}
        }
        #expect(await ask(panel, "Hello"))
        #expect(panel.quota == AgentQuota(windows: [window], updatedAt: t0))
        #expect(provider.requests.count == 1)

        // The window is over when its reset has passed: it is out of date, not "0 %".
        #expect(panel.quotaSummary(at: t0)?.primaryWindow?.percent == 20)
        #expect(panel.quotaSummary(at: t0.addingTimeInterval(31)) == nil)

        panel.refreshQuota()
        #expect(provider.requests.count == 1)

        panel.newConversation()
        #expect(panel.quota == nil)
    }

    @Test func aProviderThatSaysNothingShowsNothing() async throws {
        let rig = try await setup([[.text("Hi")]])
        let (panel, provider) = (rig.panel, rig.provider)
        defer {
            panel.shutdown()
            rig.session.stop()
            withExtendedLifetime(rig.folder) {}
        }
        #expect(await ask(panel, "Hello"))
        #expect(panel.quota == nil)
    }
}

@Suite struct AgentQuotaSummaryTests {
    private func quota(_ windows: [AgentLimitWindow], context: AgentContextUsage? = nil) -> AgentQuota {
        AgentQuota(context: context, windows: windows, updatedAt: t0)
    }

    @Test func nothingReportedGivesNoSummary() {
        #expect(AgentQuotaSummary(nil, now: t0) == nil)
        #expect(AgentQuotaSummary(quota([]), now: t0) == nil)
    }

    @Test func aRejectedWindowComesFirstThenTheFiveHourOne() throws {
        let summary = try #require(
            AgentQuotaSummary(
                quota([
                    AgentLimitWindow(kind: .sevenDay, usedFraction: 0.1),
                    AgentLimitWindow(kind: .fiveHour, usedFraction: 0.5),
                    AgentLimitWindow(kind: .overage, status: .rejected),
                ]), now: t0))
        #expect(summary.windows.map(\.kind) == [.overage, .fiveHour, .sevenDay])
        #expect(summary.primaryWindow?.isRejected == true)
    }

    @Test func percentsAreRoundedAndUnknownStaysUnknown() throws {
        let summary = try #require(
            AgentQuotaSummary(
                quota([AgentLimitWindow(kind: .fiveHour)], context: AgentContextUsage(used: 1, size: 3)), now: t0))
        #expect(summary.contextPercent == 33)
        #expect(summary.primaryWindow?.percent == nil)
        let noSize = try #require(AgentQuotaSummary(quota([], context: AgentContextUsage(used: 9)), now: t0))
        #expect(noSize.contextPercent == nil && noSize.contextUsed == 9)
        #expect(!noSize.hasCompactText)
    }

    @Test func textSaysOnlyWhatIsKnown() throws {
        let summary = try #require(
            AgentQuotaSummary(
                quota(
                    [AgentLimitWindow(kind: .fiveHour, usedFraction: 0.72, resetsAt: t0.addingTimeInterval(3600))],
                    context: AgentContextUsage(used: 27, size: 100)), now: t0))
        let locale = Locale(identifier: "en_US")
        let zone = try #require(TimeZone(identifier: "UTC"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let compact = try #require(AgentQuotaText.compact(summary, now: t0, locale: locale, calendar: calendar))
        #expect(compact.contains("27%") && compact.contains("72%"))
        let detail = AgentQuotaText.detail(summary, now: t0, canRefresh: false, locale: locale, calendar: calendar)
        #expect(detail.contains("27 / 100") && detail.contains("next reply"))

        let bare = try #require(AgentQuotaSummary(quota([AgentLimitWindow(kind: .requests, remaining: 4)]), now: t0))
        let text = try #require(AgentQuotaText.compact(bare, now: t0, locale: locale, calendar: calendar))
        #expect(!text.contains("%"))
    }
}
