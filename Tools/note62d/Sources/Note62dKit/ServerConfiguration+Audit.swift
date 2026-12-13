import Foundation

/// What the writes of agents may take (docs/13, "Limity"): the version history of a vault is kept under
/// `historyMaxBytes` (the oldest versions go first), one token may have `maxPendingProposals` proposals of
/// `maxPendingProposalBytes` together waiting in the inbox, and makes at most `writesPerMinute` write calls
/// (0 = no limit). One token may also have at most `notifyConnectionsPerToken` WebSockets of the notifications open
/// in one vault.
public struct WriteLimits: Sendable, Equatable {
    public var historyMaxBytes = 256 * 1_048_576
    public var maxPendingProposals = 20
    public var maxPendingProposalBytes = 4 * 1_048_576
    public var writesPerMinute = 60
    public var notifyConnectionsPerToken = 8
}

extension ServerConfiguration {
    /// The `[audit]` section (and `NOTE62D_AUDIT_MAX_BYTES`): when the audit log rotates and how many old files stay.
    static func applyAudit(
        file: [String: TOMLValue], maxBytes environment: String?, to result: inout ServerConfiguration
    ) throws {
        let audit = try section("audit", in: file)
        try reject(unknown: audit, allowed: ["max_bytes", "keep"], in: "[audit]")
        if let text = environment {
            guard let number = Int(text) else { throw ConfigurationError("NOTE62D_AUDIT_MAX_BYTES must be a number.") }
            result.auditMaxBytes = number
        } else if let number = try int("max_bytes", in: audit, "[audit]") {
            result.auditMaxBytes = number
        }
        result.auditKeep = try int("keep", in: audit, "[audit]") ?? result.auditKeep
        guard result.auditMaxBytes >= 4096 else { throw ConfigurationError("[audit] max_bytes must be at least 4096.") }
        guard (1...100).contains(result.auditKeep) else { throw ConfigurationError("[audit] keep must be 1 to 100.") }
    }

    /// The `[limits]` section (and `NOTE62D_WRITES_PER_MINUTE`, `NOTE62D_HISTORY_MAX_BYTES`).
    static func applyLimits(
        file: [String: TOMLValue], writesPerMinute: String?, historyBytes: String?, to result: inout ServerConfiguration
    ) throws {
        let limits = try section("limits", in: file)
        try reject(
            unknown: limits,
            allowed: [
                "history_max_bytes", "max_pending_proposals", "max_pending_proposal_bytes", "writes_per_minute",
                "notify_connections_per_token",
            ], in: "[limits]")
        result.limits.historyMaxBytes =
            try int("history_max_bytes", in: limits, "[limits]") ?? result.limits.historyMaxBytes
        result.limits.maxPendingProposals =
            try int("max_pending_proposals", in: limits, "[limits]") ?? result.limits.maxPendingProposals
        result.limits.maxPendingProposalBytes =
            try int("max_pending_proposal_bytes", in: limits, "[limits]") ?? result.limits.maxPendingProposalBytes
        result.limits.writesPerMinute =
            try int("writes_per_minute", in: limits, "[limits]") ?? result.limits.writesPerMinute
        result.limits.notifyConnectionsPerToken =
            try int("notify_connections_per_token", in: limits, "[limits]") ?? result.limits.notifyConnectionsPerToken
        guard (1...1000).contains(result.limits.notifyConnectionsPerToken) else {
            throw ConfigurationError("[limits] notify_connections_per_token must be 1 to 1000.")
        }
        if let text = writesPerMinute {
            guard let number = Int(text) else {
                throw ConfigurationError("NOTE62D_WRITES_PER_MINUTE must be a number.")
            }
            result.limits.writesPerMinute = number
        }
        if let text = historyBytes {
            guard let number = Int(text) else {
                throw ConfigurationError("NOTE62D_HISTORY_MAX_BYTES must be a number.")
            }
            result.limits.historyMaxBytes = number
        }
        guard result.limits.historyMaxBytes >= 1_048_576 else {
            throw ConfigurationError("[limits] history_max_bytes must be at least 1048576.")
        }
        guard (1...1000).contains(result.limits.maxPendingProposals), result.limits.maxPendingProposalBytes >= 4096
        else {
            throw ConfigurationError(
                "[limits] max_pending_proposals must be 1 to 1000 and max_pending_proposal_bytes at least 4096.")
        }
        guard (0...100_000).contains(result.limits.writesPerMinute) else {
            throw ConfigurationError("[limits] writes_per_minute must be 0 (no limit) to 100000.")
        }
    }

    /// WebDAV writes the vault directly, so a token that may only propose cannot have the `dav` scope. An ACP agent
    /// writes a working copy that is applied to the vault, and has no proposals either: no `acp` scope.
    static func rejectProposalsWithDAV(
        _ mode: AccessToken.WriteMode, _ scopes: Set<AccessToken.Scope>, _ name: String
    ) throws {
        if mode == .proposals && scopes.contains(.dav) {
            throw ConfigurationError(
                "Token '\(name)': permission \"propose\" cannot have the dav scope, WebDAV changes the vault directly. "
                    + "Give the sync client a token of its own with permission write.")
        }
        if mode == .proposals && scopes.contains(.acp) {
            throw ConfigurationError(
                "Token '\(name)': permission \"propose\" cannot have the acp scope, a remote agent has no proposals. "
                    + "Give the agent a token of its own with permission read or write.")
        }
    }

    /// `read`, `write`, or `propose` (a write token whose changes only become proposals in the inbox).
    static func parsePermission(_ text: String, _ name: String) throws -> (Permission, AccessToken.WriteMode) {
        if text == "propose" { return (.write, .proposals) }
        guard let permission = Permission(rawValue: text) else {
            throw ConfigurationError("Token '\(name)': permission must be read, write or propose, not '\(text)'.")
        }
        return (permission, .direct)
    }
}
