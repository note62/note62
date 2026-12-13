import Foundation

// What an agent says about its limits (docs/08, "Limity agenta"): the fill of the context window, the cost, and the
// windows of a subscription or of an API key. Every field is optional: what did not arrive is unknown, never zero.
// Nothing here asks a model for anything; the values come with what the agent sends anyway.

/// How much of the context window of the model is in use (`usage_update` of ACP).
public struct AgentContextUsage: Sendable, Hashable {
    /// Tokens in the context now.
    public var used: Int
    /// The size of the window in tokens, when the agent says it.
    public var size: Int?

    public init(used: Int, size: Int? = nil) {
        self.used = used
        self.size = size
    }

    /// The fill from 0 to 1 (more is clamped); `nil` when the size is not known.
    public var fraction: Double? {
        guard let size, size > 0 else { return nil }
        return min(1, max(0, Double(used) / Double(size)))
    }
}

/// The cost of the session as the agent reports it (`usage_update.cost`).
public struct AgentCost: Sendable, Hashable {
    public var amount: Double
    /// ISO 4217 code ("USD").
    public var currency: String

    public init(amount: Double, currency: String) {
        self.amount = amount
        self.currency = currency
    }
}

/// One window of a limit: a period of a subscription (five hours, seven days), or a rate limit of the API (requests,
/// tokens).
public struct AgentLimitWindow: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case fiveHour
        case sevenDay
        case sevenDayOpus
        case sevenDaySonnet
        case overage
        case requests
        case tokens
        case inputTokens
        case outputTokens
        /// A window of a newer agent: the name as it came.
        case other(String)
    }

    public enum Status: Sendable, Hashable {
        case allowed
        case warning
        case rejected
    }

    public var kind: Kind
    /// How much of the window is used, from 0 to 1.
    public var usedFraction: Double?
    /// The size of the window in requests or tokens (API only).
    public var limit: Int?
    public var remaining: Int?
    public var resetsAt: Date?
    public var status: Status?

    public init(
        kind: Kind, usedFraction: Double? = nil, limit: Int? = nil, remaining: Int? = nil, resetsAt: Date? = nil,
        status: Status? = nil
    ) {
        self.kind = kind
        self.usedFraction = usedFraction.map { min(1, max(0, $0)) }
        self.limit = limit
        self.remaining = remaining
        self.resetsAt = resetsAt
        self.status = status
    }
}

/// What one message brought: any of the parts may be missing.
public struct AgentQuotaUpdate: Sendable, Hashable {
    public var context: AgentContextUsage?
    public var cost: AgentCost?
    public var windows: [AgentLimitWindow]

    public init(context: AgentContextUsage? = nil, cost: AgentCost? = nil, windows: [AgentLimitWindow] = []) {
        self.context = context
        self.cost = cost
        self.windows = windows
    }

    public var isEmpty: Bool { context == nil && cost == nil && windows.isEmpty }
}

/// The limits and the usage of one agent as last known, with the time the values arrived.
public struct AgentQuota: Sendable, Hashable {
    public var context: AgentContextUsage?
    public var cost: AgentCost?
    public var windows: [AgentLimitWindow]
    /// When the newest of the values arrived (the clock of the caller).
    public var updatedAt: Date

    public init(
        context: AgentContextUsage? = nil, cost: AgentCost? = nil, windows: [AgentLimitWindow] = [], updatedAt: Date
    ) {
        self.context = context
        self.cost = cost
        self.windows = windows
        self.updatedAt = updatedAt
    }

    /// Whether there is anything to show.
    public var isEmpty: Bool { context == nil && cost == nil && windows.isEmpty }

    /// The quota after `update` came at `date`: what the update carries replaces the older value of the same
    /// part (a window by its kind), what it does not carry stays.
    public func applying(_ update: AgentQuotaUpdate, at date: Date) -> AgentQuota {
        guard !update.isEmpty else { return self }
        var result = self
        if let context = update.context { result.context = context }
        if let cost = update.cost { result.cost = cost }
        for window in update.windows {
            if let index = result.windows.firstIndex(where: { $0.kind == window.kind }) {
                result.windows[index] = window
            } else {
                result.windows.append(window)
            }
        }
        result.updatedAt = date
        return result
    }

    /// The same values as a first report: `update` taken at `date`.
    public init(_ update: AgentQuotaUpdate, at date: Date) {
        self.init(context: update.context, cost: update.cost, windows: update.windows, updatedAt: date)
    }
}

// MARK: - ACP

extension AgentQuotaUpdate {
    /// `usage_update` of ACP (agentclientprotocol.com/rfds/session-usage): `used`, `size` and an optional `cost`;
    /// the window of a subscription some agents add in `_meta`.
    init(usageUpdate value: JSONValue?) {
        var context: AgentContextUsage?
        if let used = value?["used"]?.intValue, used >= 0 {
            context = AgentContextUsage(used: used, size: value?["size"]?.intValue.flatMap { $0 > 0 ? $0 : nil })
        }
        var cost: AgentCost?
        let costValue = value?["cost"]
        if let amount = costValue?["amount"]?.numberValue, amount >= 0, amount.isFinite {
            let currency = costValue?["currency"]?.stringValue ?? ""
            if !currency.isEmpty { cost = AgentCost(amount: amount, currency: currency) }
        }
        self.init(context: context, cost: cost, windows: AgentLimitWindow.windows(inMeta: value?["_meta"]))
    }
}

extension AgentLimitWindow {
    /// The windows the adapter of Claude Code puts into `_meta["_claude/rateLimit"]`. The shape is not documented, so
    /// it is read loosely: an object with the fields of a window, an array of them, or an object of windows named by
    /// their kind. What does not look like a window is ignored.
    static func windows(inMeta meta: JSONValue?) -> [AgentLimitWindow] {
        guard let value = meta?["_claude/rateLimit"] else { return [] }
        if let items = value.arrayValue { return items.compactMap { window(from: $0, name: nil) } }
        guard let object = value.objectValue else { return [] }
        if let single = window(from: value, name: nil) { return [single] }
        return object.sorted { $0.key < $1.key }.compactMap { window(from: $0.value, name: $0.key) }
    }

    private static func window(from value: JSONValue, name: String?) -> AgentLimitWindow? {
        guard value.objectValue != nil else { return nil }
        let rawKind = value["rateLimitType"]?.stringValue ?? value["type"]?.stringValue ?? name
        var fraction: Double?
        if let utilization = value["utilization"]?.numberValue {
            // A fraction (0 to 1) or a percentage (above 1).
            fraction = utilization > 1 ? utilization / 100 : utilization
        } else if let percent = (value["usedPercent"] ?? value["used_percent"] ?? value["percentUsed"])?.numberValue {
            fraction = percent / 100
        }
        if let fraction, !fraction.isFinite || fraction < 0 { return nil }
        let reset = (value["resetsAt"] ?? value["resets_at"] ?? value["resetAt"]).flatMap(date(from:))
        let status = value["status"]?.stringValue.flatMap(Status.init(wire:))
        guard fraction != nil || reset != nil || status != nil else { return nil }
        return AgentLimitWindow(
            kind: rawKind.map(Kind.init(wire:)) ?? .other("limit"), usedFraction: fraction, resetsAt: reset,
            status: status)
    }

    /// A time as a number of seconds (or milliseconds) since 1970, or as an ISO 8601 text.
    static func date(from value: JSONValue) -> Date? {
        if let number = value.numberValue, number.isFinite, number > 0 {
            return Date(timeIntervalSince1970: number > 1e11 ? number / 1000 : number)
        }
        guard let text = value.stringValue else { return nil }
        return parseISO8601(text)
    }

    static func parseISO8601(_ text: String) -> Date? {
        let plain = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? fractional.parse(text)) ?? (try? plain.parse(text))
    }
}

extension AgentLimitWindow.Kind {
    init(wire: String) {
        switch wire {
        case "five_hour": self = .fiveHour
        case "seven_day": self = .sevenDay
        case "seven_day_opus": self = .sevenDayOpus
        case "seven_day_sonnet": self = .sevenDaySonnet
        case "overage": self = .overage
        default: self = .other(wire)
        }
    }
}

extension AgentLimitWindow.Status {
    init?(wire: String) {
        switch wire {
        case "allowed": self = .allowed
        case "allowed_warning": self = .warning
        case "rejected": self = .rejected
        default: return nil
        }
    }
}

// MARK: - Direct API

extension AgentQuotaUpdate {
    /// The headers of the rate limits Anthropic sends with every answer
    /// (platform.claude.com/docs/en/api/rate-limits): `anthropic-ratelimit-{requests,tokens,input-tokens,
    /// output-tokens}-{limit,remaining,reset}`; the reset is an RFC 3339 time. Names in lower case. A group with
    /// none of the three headers gives no window.
    init(anthropicHeaders headers: [String: String]) {
        let groups: [(String, AgentLimitWindow.Kind)] = [
            ("requests", .requests), ("tokens", .tokens), ("input-tokens", .inputTokens),
            ("output-tokens", .outputTokens),
        ]
        var windows: [AgentLimitWindow] = []
        for (name, kind) in groups {
            let prefix = "anthropic-ratelimit-\(name)-"
            let limit = headers[prefix + "limit"].flatMap(Self.count)
            let remaining = headers[prefix + "remaining"].flatMap(Self.count)
            let reset = headers[prefix + "reset"].flatMap {
                AgentLimitWindow.parseISO8601($0.trimmingCharacters(in: .whitespaces))
            }
            guard limit != nil || remaining != nil || reset != nil else { continue }
            var used: Double?
            if let limit, let remaining, limit > 0 { used = Double(limit - remaining) / Double(limit) }
            windows.append(
                AgentLimitWindow(kind: kind, usedFraction: used, limit: limit, remaining: remaining, resetsAt: reset))
        }
        self.init(windows: windows)
    }

    private static func count(_ text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespaces)).flatMap { $0 >= 0 ? $0 : nil }
    }
}

extension JSONValue {
    /// An integer or a decimal number.
    var numberValue: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value
        default: nil
        }
    }
}
