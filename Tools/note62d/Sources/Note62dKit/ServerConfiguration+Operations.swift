import Foundation

/// The metrics endpoint and the protection of `/healthz` (docs/13, "Provoz a monitoring"). Metrics are off by
/// default; when they are on, they need a token of their own that opens nothing else.
public struct MonitoringConfiguration: Sendable, Equatable {
    /// `GET /metrics` answers (Prometheus text format); off: 404.
    public var metrics = false
    /// The bearer token of `/metrics` (a secret or `sha256:` digest of it). Also opens `/healthz` when that is not public.
    public var token: String?
    /// `/healthz` answers without a token (what a container health check needs). Off: it needs the monitoring token.
    public var healthzPublic = true
}

/// Limits of requests and of failed logins (docs/13, "Omezení počtu požadavků"). A limit of 0 turns that limit off.
public struct RateLimitConfiguration: Sendable, Equatable {
    /// Requests of one token to the MCP endpoint per minute (a burst of one minute is allowed).
    public var requestsPerMinute = 600
    /// Requests of one token with the dav scope per minute; a sync of a big vault makes many small requests.
    public var davRequestsPerMinute = 6000
    /// Requests of one calendar feed per minute (calendar clients ask every few minutes).
    public var feedRequestsPerMinute = 60
    /// A client address that sends this many wrong secrets within `failedLoginWindowSeconds` is refused for `lockoutSeconds`.
    public var failedLogins = 20
    public var failedLoginWindowSeconds = 600
    public var lockoutSeconds = 300
    /// Addresses (or networks, `10.0.0.0/8`) of the reverse proxies whose `X-Forwarded-For` is believed. Empty: the
    /// header is never believed, the address of the connection is the client.
    public var trustedProxies: [String] = []
}

extension ServerConfiguration {
    /// `[monitoring]`, `[rate_limit]` and `[server] token_store` with their `NOTE62D_*` variables.
    static func applyOperations(
        file: [String: TOMLValue], server: [String: TOMLValue], env: (String) -> String?,
        to result: inout ServerConfiguration
    ) throws {
        result.tokenStore = try env("TOKEN_STORE") ?? string("token_store", in: server, "[server]")
        try result.validateTokenStoreOutsideVaults()

        let monitoring = try section("monitoring", in: file)
        try reject(unknown: monitoring, allowed: ["metrics", "token", "healthz_public"], in: "[monitoring]")
        if let text = env("METRICS") {
            result.monitoring.metrics = try boolean(text, "NOTE62D_METRICS")
        } else {
            result.monitoring.metrics = try bool("metrics", in: monitoring, "[monitoring]") ?? false
        }
        result.monitoring.token = try env("METRICS_TOKEN") ?? string("token", in: monitoring, "[monitoring]")
        if let text = env("HEALTHZ_PUBLIC") {
            result.monitoring.healthzPublic = try boolean(text, "NOTE62D_HEALTHZ_PUBLIC")
        } else {
            result.monitoring.healthzPublic = try bool("healthz_public", in: monitoring, "[monitoring]") ?? true
        }
        if result.monitoring.metrics && result.monitoring.token == nil {
            throw ConfigurationError("[monitoring] metrics = true needs a token of its own (token).")
        }
        if !result.monitoring.healthzPublic && result.monitoring.token == nil {
            throw ConfigurationError("[monitoring] healthz_public = false needs the monitoring token.")
        }

        let limit = try section("rate_limit", in: file)
        try reject(
            unknown: limit,
            allowed: [
                "requests_per_minute", "dav_requests_per_minute", "feed_requests_per_minute", "failed_logins",
                "failed_login_window_seconds", "lockout_seconds", "trusted_proxies",
            ], in: "[rate_limit]")
        func number(_ key: String, _ variable: String?, _ current: Int, _ range: ClosedRange<Int>) throws -> Int {
            var value = current
            if let variable, let text = env(variable) {
                guard let parsed = Int(text) else { throw ConfigurationError("NOTE62D_\(variable) must be a number.") }
                value = parsed
            } else if let parsed = try int(key, in: limit, "[rate_limit]") {
                value = parsed
            }
            guard range.contains(value) else {
                throw ConfigurationError("[rate_limit] \(key) must be \(range.lowerBound) to \(range.upperBound).")
            }
            return value
        }
        var rate = result.rateLimit
        rate.requestsPerMinute = try number(
            "requests_per_minute", "REQUESTS_PER_MINUTE", rate.requestsPerMinute, 0...1_000_000)
        rate.davRequestsPerMinute = try number(
            "dav_requests_per_minute", "DAV_REQUESTS_PER_MINUTE", rate.davRequestsPerMinute, 0...10_000_000)
        rate.feedRequestsPerMinute = try number(
            "feed_requests_per_minute", nil, rate.feedRequestsPerMinute, 0...1_000_000)
        rate.failedLogins = try number("failed_logins", "FAILED_LOGINS", rate.failedLogins, 0...1_000_000)
        rate.failedLoginWindowSeconds = try number(
            "failed_login_window_seconds", nil, rate.failedLoginWindowSeconds, 1...86_400)
        rate.lockoutSeconds = try number("lockout_seconds", nil, rate.lockoutSeconds, 1...86_400)
        rate.trustedProxies =
            try env("TRUSTED_PROXIES").map(list) ?? strings("trusted_proxies", in: limit, "[rate_limit]") ?? []
        for proxy in rate.trustedProxies where IPNetwork(parsing: proxy) == nil {
            throw ConfigurationError(
                "[rate_limit] trusted_proxies: '\(proxy)' is not an address or a network (10.0.0.0/8).")
        }
        result.rateLimit = rate
    }

    /// `[dav]` (and `NOTE62D_DAV`, `NOTE62D_DAV_MAX_REQUEST_BYTES`).
    static func applyDAV(
        section dav: [String: TOMLValue], env: (String) -> String?, to result: inout ServerConfiguration
    ) throws {
        if let text = env("DAV") {
            result.davEnabled = try boolean(text, "NOTE62D_DAV")
        } else {
            result.davEnabled = try bool("enabled", in: dav, "[dav]") ?? false
        }
        if let text = env("DAV_MAX_REQUEST_BYTES") {
            guard let number = Int(text) else {
                throw ConfigurationError("NOTE62D_DAV_MAX_REQUEST_BYTES must be a number.")
            }
            result.maxRequestBytes = number
        } else if let number = try int("max_request_bytes", in: dav, "[dav]") {
            result.maxRequestBytes = number
        }
        guard result.maxRequestBytes >= 1024 else {
            throw ConfigurationError("max_request_bytes must be at least 1024.")
        }
    }
}

extension ServerConfiguration {
    /// The token store and `first-token.txt` (both in the folder of the store) must not lie inside a served vault:
    /// a client with write access to that vault could overwrite the tokens of the whole instance. Compared by the
    /// real place (symbolic links resolved; the part that does not exist yet is appended as it is).
    func validateTokenStoreOutsideVaults() throws {
        guard let tokenStore, !tokenStore.isEmpty else { return }
        let folder = NoteServer.canonicalComponents(
            URL(fileURLWithPath: tokenStore).deletingLastPathComponent())
        for vault in vaults {
            let root = NoteServer.canonicalComponents(URL(fileURLWithPath: vault.path))
            guard folder.starts(with: root) else { continue }
            throw ConfigurationError(
                "token_store (\(tokenStore)) lies inside the vault '\(vault.name)', where a client with write access "
                    + "could overwrite the tokens of the whole instance (the same holds for first-token.txt next to "
                    + "it). Set token_store to a file in a folder outside of every vault.")
        }
    }
}
