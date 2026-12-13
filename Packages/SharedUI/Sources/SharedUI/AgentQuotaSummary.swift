import AgentKit
import Foundation

/// What the status bar shows about the limits of the agent of the panel (docs/09): the numbers of `AgentQuota` made
/// ready for the display at a moment. It holds no text, so it needs no language; `AgentQuotaText` writes the words.
public struct AgentQuotaSummary: Sendable, Equatable {
    public struct Window: Sendable, Equatable {
        public var kind: AgentLimitWindow.Kind
        /// How much of the window is used, in whole percent; `nil` when the agent did not say.
        public var percent: Int?
        public var limit: Int?
        public var remaining: Int?
        public var resetsAt: Date?
        /// The agent says the limit is reached.
        public var isRejected: Bool
    }

    /// The fill of the context window in whole percent; `nil` without the size of the window.
    public var contextPercent: Int?
    public var contextUsed: Int?
    public var contextSize: Int?
    public var cost: AgentCost?
    /// The windows that are still running (one whose reset has passed is out of date and is left out), the ones that
    /// matter most first.
    public var windows: [Window]
    /// When the agent last reported anything.
    public var updatedAt: Date

    /// The window the short text shows: a reached limit first, then the five-hour window, the weekly ones and the
    /// limits of the API.
    public var primaryWindow: Window? { windows.first }

    /// Whether there is anything to show in the short text.
    public var hasCompactText: Bool { contextPercent != nil || primaryWindow != nil }

    /// `nil` when the agent has said nothing that can be shown: the status bar shows nothing then.
    public init?(_ quota: AgentQuota?, now: Date) {
        guard let quota, !quota.isEmpty else { return nil }
        contextUsed = quota.context?.used
        contextSize = quota.context?.size
        contextPercent = quota.context?.fraction.map(Self.percent)
        cost = quota.cost
        updatedAt = quota.updatedAt
        windows = quota.windows
            .filter { $0.resetsAt.map { $0 > now } ?? true }
            .map { window in
                Window(
                    kind: window.kind, percent: window.usedFraction.map(Self.percent), limit: window.limit,
                    remaining: window.remaining, resetsAt: window.resetsAt, isRejected: window.status == .rejected)
            }
            .sorted { Self.rank($0) < Self.rank($1) }
        // A report whose every part is gone (the only window has reset) is out of date, not "zero".
        if contextUsed == nil && cost == nil && windows.isEmpty { return nil }
    }

    private static func percent(_ fraction: Double) -> Int { Int((fraction * 100).rounded()) }

    private static func rank(_ window: Window) -> Int {
        if window.isRejected { return -1 }
        switch window.kind {
        case .fiveHour: return 0
        case .sevenDay: return 1
        case .sevenDaySonnet: return 2
        case .sevenDayOpus: return 3
        case .overage: return 4
        case .tokens: return 5
        case .requests: return 6
        case .inputTokens: return 7
        case .outputTokens: return 8
        case .other: return 9
        }
    }
}
