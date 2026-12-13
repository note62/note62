import Foundation
import Testing

@testable import AgentKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("Agent quota: ACP")
struct AgentQuotaACPTests {
    @Test func usageUpdateGivesContextAndCost() {
        let update = ACPSessionUpdate(
            [
                "sessionUpdate": "usage_update", "used": 53000, "size": 200_000,
                "cost": ["amount": 0.045, "currency": "USD"],
            ])
        guard case .usage(let quota) = update else {
            Issue.record("usage expected")
            return
        }
        #expect(quota.context == AgentContextUsage(used: 53000, size: 200_000))
        #expect(quota.context?.fraction == 0.265)
        #expect(quota.cost == AgentCost(amount: 0.045, currency: "USD"))
        #expect(quota.windows.isEmpty)
    }

    @Test func whatDidNotComeIsUnknownNotZero() {
        let bare = AgentQuotaUpdate(usageUpdate: ["sessionUpdate": "usage_update"])
        #expect(bare.isEmpty)
        let noSize = AgentQuotaUpdate(usageUpdate: ["used": 10])
        #expect(noSize.context == AgentContextUsage(used: 10, size: nil))
        #expect(noSize.context?.fraction == nil)
        #expect(noSize.cost == nil)
        // A cost without a currency, a negative number or a size of zero is not taken.
        let broken = AgentQuotaUpdate(usageUpdate: ["used": 5, "size": 0, "cost": ["amount": 1.0]])
        #expect(broken.context?.size == nil && broken.cost == nil)
    }

    @Test func fillIsClampedToTheWindow() {
        #expect(AgentContextUsage(used: 300, size: 200).fraction == 1)
    }

    @Test func claudeWindowInMetaIsReadWithItsReset() {
        let update = AgentQuotaUpdate(
            usageUpdate: [
                "used": 1, "size": 100,
                "_meta": [
                    "_claude/rateLimit": [
                        "status": "allowed_warning", "resetsAt": 1_800_003_600, "rateLimitType": "five_hour",
                        "utilization": 0.72,
                    ]
                ],
            ])
        #expect(
            update.windows == [
                AgentLimitWindow(
                    kind: .fiveHour, usedFraction: 0.72, resetsAt: Date(timeIntervalSince1970: 1_800_003_600),
                    status: .warning)
            ])
    }

    @Test func windowShapesAreReadLoosely() {
        // A percentage, a reset in milliseconds and in ISO 8601, windows named by their kind, an array.
        let percent = AgentLimitWindow.windows(
            inMeta: [
                "_claude/rateLimit": ["rateLimitType": "seven_day", "utilization": 45, "resetsAt": 1_800_003_600_000]
            ])
        #expect(percent.first?.usedFraction == 0.45)
        #expect(percent.first?.resetsAt == Date(timeIntervalSince1970: 1_800_003_600))

        let named = AgentLimitWindow.windows(
            inMeta: [
                "_claude/rateLimit": [
                    "seven_day": ["utilization": 0.1], "five_hour": ["resetsAt": "2027-01-15T08:00:00Z"],
                ]
            ])
        #expect(named.map(\.kind) == [.fiveHour, .sevenDay])
        #expect(named[0].resetsAt == AgentLimitWindow.parseISO8601("2027-01-15T08:00:00Z"))
        #expect(named[0].usedFraction == nil)

        let array = AgentLimitWindow.windows(
            inMeta: ["_claude/rateLimit": [["status": "rejected", "rateLimitType": "overage"], ["x": 1]]])
        #expect(array == [AgentLimitWindow(kind: .overage, status: .rejected)])
    }

    @Test func unknownShapesAreIgnored() {
        #expect(AgentLimitWindow.windows(inMeta: nil).isEmpty)
        #expect(AgentLimitWindow.windows(inMeta: ["other": 1]).isEmpty)
        #expect(AgentLimitWindow.windows(inMeta: ["_claude/rateLimit": "text"]).isEmpty)
        #expect(AgentLimitWindow.windows(inMeta: ["_claude/rateLimit": ["colour": "red"]]).isEmpty)
        #expect(AgentLimitWindow.windows(inMeta: ["_claude/rateLimit": ["utilization": "high"]]).isEmpty)
    }

    @Test func clientPassesTheWindowOfAnyUpdateAsAnEvent() async throws {
        let rig = try await ACPHarness.make { agent, method, id, params in
            guard method == "session/prompt" else { return }
            let session = params["sessionId"]?.stringValue ?? ""
            await agent.update(
                session,
                [
                    "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Hi"],
                    "_meta": ["_claude/rateLimit": ["rateLimitType": "five_hour", "utilization": 0.5]],
                ])
            await agent.update(
                session,
                [
                    "sessionUpdate": "usage_update", "used": 7, "size": 70,
                    "_meta": ["_claude/rateLimit": ["rateLimitType": "seven_day", "utilization": 0.2]],
                ])
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        let session = try await rig.openSession()
        _ = try await rig.client.prompt(session: session, [.text("Hi")])

        await eventually("both reports") { await rig.log.events.count >= 3 }
        let events = await rig.log.events
        let quotas: [AgentQuotaUpdate] = events.compactMap {
            if case .quota(_, let update) = $0 { update } else { nil }
        }
        // The chunk gives one event; the usage update carries its own window and gives none.
        #expect(quotas == [AgentQuotaUpdate(windows: [AgentLimitWindow(kind: .fiveHour, usedFraction: 0.5)])])
        let updates = await rig.log.updates()
        let usage: [AgentQuotaUpdate] = updates.compactMap { if case .usage(let quota) = $0 { quota } else { nil } }
        #expect(usage.first?.context == AgentContextUsage(used: 7, size: 70))
        #expect(usage.first?.windows.first?.kind == .sevenDay)
        await rig.client.shutdown()
    }
}

@Suite("Agent quota: values")
struct AgentQuotaValueTests {
    @Test func laterReportsReplaceEarlierOnesPartByPart() {
        var quota = AgentQuota(
            AgentQuotaUpdate(
                context: AgentContextUsage(used: 1, size: 10),
                windows: [AgentLimitWindow(kind: .fiveHour, usedFraction: 0.1)]),
            at: t0)
        let later = t0.addingTimeInterval(60)
        quota = quota.applying(
            AgentQuotaUpdate(windows: [AgentLimitWindow(kind: .sevenDay, usedFraction: 0.3)]), at: later)
        // The context stays, the new window is added, the time moves.
        #expect(quota.context == AgentContextUsage(used: 1, size: 10))
        #expect(quota.windows.map(\.kind) == [.fiveHour, .sevenDay])
        #expect(quota.updatedAt == later)

        quota = quota.applying(
            AgentQuotaUpdate(windows: [AgentLimitWindow(kind: .fiveHour, usedFraction: 0.9)]), at: later)
        #expect(quota.windows.map(\.usedFraction) == [0.9, 0.3])
    }

    @Test func anEmptyReportChangesNothing() {
        let quota = AgentQuota(AgentQuotaUpdate(context: AgentContextUsage(used: 1)), at: t0)
        #expect(quota.applying(AgentQuotaUpdate(), at: t0.addingTimeInterval(5)) == quota)
    }
}

@Suite("Agent quota: Claude API headers")
struct AgentQuotaHeaderTests {
    private static let headers = [
        "anthropic-ratelimit-requests-limit": "50", "anthropic-ratelimit-requests-remaining": "40",
        "anthropic-ratelimit-requests-reset": "2027-01-15T08:00:00Z",
        "anthropic-ratelimit-tokens-limit": "40000", "anthropic-ratelimit-tokens-remaining": "10000",
        "anthropic-ratelimit-tokens-reset": "2027-01-15T08:00:30.5Z",
        "anthropic-ratelimit-output-tokens-remaining": "7",
        "retry-after": "3",
    ]

    @Test func headersBecomeWindows() {
        let update = AgentQuotaUpdate(anthropicHeaders: Self.headers)
        #expect(update.windows.map(\.kind) == [.requests, .tokens, .outputTokens])
        let requests = update.windows[0]
        #expect(requests.limit == 50 && requests.remaining == 40)
        #expect(requests.usedFraction == 0.2)
        #expect(requests.resetsAt == AgentLimitWindow.parseISO8601("2027-01-15T08:00:00Z"))
        #expect(update.windows[1].usedFraction == 0.75)
        #expect(update.windows[1].resetsAt != nil)
        // Only the remaining count came: no fraction, nothing made up.
        #expect(update.windows[2].remaining == 7 && update.windows[2].usedFraction == nil)
    }

    @Test func noHeadersMeansNoWindows() {
        #expect(AgentQuotaUpdate(anthropicHeaders: ["retry-after": "3"]).isEmpty)
        #expect(AgentQuotaUpdate(anthropicHeaders: ["anthropic-ratelimit-requests-limit": "abc"]).isEmpty)
    }

    @Test func providerAttachesTheHeadersOfTheAnswer() async throws {
        let transport = MockTransport([
            .response(status: 200, headers: Self.headers, chunks: Stream.text(["Ahoj"]))
        ])
        let events = try await collect(
            claude(transport).respond(
                to: ProviderRequest(
                    system: "S", messages: [AgentMessage(role: .user, text: "Hi")], tools: [], maxOutputTokens: 16)))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.quota.windows.map(\.kind) == [.requests, .tokens, .outputTokens])
    }

    @Test func sessionReportsTheLimitsOnlyWhenThereAreAny() async throws {
        let with = ProviderResponse(
            message: AgentMessage(role: .assistant, text: "a"), stopReason: .endTurn, usage: TokenUsage(),
            quota: AgentQuotaUpdate(windows: [AgentLimitWindow(kind: .requests, remaining: 3)]))
        let without = ScriptedProvider.reply("b")
        let env = try await Env(files: ["Plan.md": "# Plan\n"], excluded: [])
        let first = try await collect(await env.session(provider: ScriptedProvider([with])).send("Hi"))
        #expect(first.contains(.quota(with.quota)))
        let second = try await collect(await env.session(provider: ScriptedProvider([without])).send("Hi"))
        #expect(!second.contains { if case .quota = $0 { true } else { false } })
    }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .double(value) }
}
