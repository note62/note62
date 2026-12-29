import Foundation

/// The endpoint a request went to, as a label of the metrics. Fixed and short: a path, a note name or a token never
/// becomes a label (anything that does not match an endpoint is `other`).
enum EndpointKind: String, CaseIterable, Sendable {
    case mcp, dav, acp, ical, upload, healthz, metrics, other
}

/// What one vault reports (docs/13, "Metriky"): counts and times of its indexing, nothing from the notes.
final class VaultMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var runs = 0
    private var errors = 0
    private var lastSeconds: Double?
    private var lastSuccess: Date?
    private var mode = "starting"
    private var unlistable: Int?

    struct Snapshot: Sendable {
        var runs: Int
        var errors: Int
        var lastSeconds: Double?
        var lastSuccess: Date?
        var watcher: String
        /// Names the encrypted transport cannot list; nil when the vault is not served encrypted.
        var unlistableNames: Int?
    }

    func indexRan(seconds: Double, now: Date = Date()) {
        lock.lock()
        runs += 1
        lastSeconds = seconds
        lastSuccess = now
        lock.unlock()
    }

    func indexFailed() {
        lock.lock()
        errors += 1
        lock.unlock()
    }

    /// `events` (the file system tells the changes), `polling` (the vault is read now and then; it is what the
    /// limit of watches gives), or `starting`.
    func watcher(_ value: String) {
        lock.lock()
        mode = value
        lock.unlock()
    }

    /// The vault is served in the encrypted transport; `count` names cannot be listed for the clients.
    func unlistableNames(_ count: Int) {
        lock.lock()
        unlistable = count
        lock.unlock()
    }

    var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            runs: runs, errors: errors, lastSeconds: lastSeconds, lastSuccess: lastSuccess, watcher: mode,
            unlistableNames: unlistable)
    }
}

/// The counters of the whole server and the text of `/metrics` (Prometheus exposition format).
final class ServerMetrics: @unchecked Sendable {
    private struct RequestKey: Hashable {
        var endpoint: EndpointKind
        var status: Int
    }

    private let lock = NSLock()
    private let started: Date
    private var requests: [RequestKey: Int] = [:]
    private var authFailures: [EndpointKind: Int] = [:]
    private var limited: [String: Int] = [:]
    private var lockouts = 0

    init(now: Date = Date()) {
        started = now
    }

    func request(_ endpoint: EndpointKind, status: Int) {
        lock.lock()
        requests[RequestKey(endpoint: endpoint, status: status), default: 0] += 1
        lock.unlock()
    }

    /// A request that carried a wrong secret.
    func authFailure(_ endpoint: EndpointKind) {
        lock.lock()
        authFailures[endpoint, default: 0] += 1
        lock.unlock()
    }

    /// `token` (a bucket was empty) or `lockout` (the client sent too many wrong secrets).
    func rateLimited(_ reason: String) {
        lock.lock()
        limited[reason, default: 0] += 1
        lock.unlock()
    }

    func lockedOut() {
        lock.lock()
        lockouts += 1
        lock.unlock()
    }

    struct VaultReport: Sendable {
        var name: String
        var ready: Bool
        var failed: Bool
        var notes: Int?
        var tasks: Int?
        var index: VaultMetrics.Snapshot
    }

    typealias Tracked = (buckets: Int, clients: Int)

    func render(vaults: [VaultReport], tracked: Tracked, now: Date = Date(), version: String) -> String {
        lock.lock()
        let requests = requests
        let failures = authFailures
        let limited = limited
        let lockouts = lockouts
        lock.unlock()
        var out = Writer()
        out.metric("note62d_info", "Version of note62d.", "gauge")
        out.sample("note62d_info", ["version": version], 1)
        out.metric("note62d_uptime_seconds", "Seconds since the server started.", "gauge")
        out.sample("note62d_uptime_seconds", [:], max(0, now.timeIntervalSince(started)))

        out.metric("note62d_http_requests_total", "Requests by endpoint and status code.", "counter")
        for key in requests.keys.sorted(by: { ($0.endpoint.rawValue, $0.status) < ($1.endpoint.rawValue, $1.status) }) {
            out.sample(
                "note62d_http_requests_total", ["endpoint": key.endpoint.rawValue, "code": String(key.status)],
                Double(requests[key] ?? 0))
        }
        out.metric("note62d_auth_failures_total", "Requests with a wrong secret, by endpoint.", "counter")
        for endpoint in EndpointKind.allCases where failures[endpoint] != nil {
            out.sample("note62d_auth_failures_total", ["endpoint": endpoint.rawValue], Double(failures[endpoint] ?? 0))
        }
        out.metric("note62d_rate_limited_total", "Requests refused with 429, by reason.", "counter")
        for reason in limited.keys.sorted() {
            out.sample("note62d_rate_limited_total", ["reason": reason], Double(limited[reason] ?? 0))
        }
        out.metric("note62d_lockouts_total", "Clients locked out after too many wrong secrets.", "counter")
        out.sample("note62d_lockouts_total", [:], Double(lockouts))
        out.metric("note62d_rate_limit_entries", "Entries in the tables of the rate limiter.", "gauge")
        out.sample("note62d_rate_limit_entries", ["table": "buckets"], Double(tracked.buckets))
        out.sample("note62d_rate_limit_entries", ["table": "clients"], Double(tracked.clients))

        out.metric("note62d_vault_ready", "1 when the vault is indexed and served.", "gauge")
        out.metric("note62d_vault_failed", "1 when indexing of the vault failed for good.", "gauge")
        out.metric("note62d_notes", "Notes in the index of the vault.", "gauge")
        out.metric("note62d_tasks", "Tasks in the index of the vault.", "gauge")
        out.metric("note62d_index_runs_total", "Indexing runs that finished.", "counter")
        out.metric("note62d_index_errors_total", "Indexing runs that failed.", "counter")
        out.metric("note62d_index_last_duration_seconds", "Duration of the last indexing run.", "gauge")
        out.metric("note62d_index_last_success_timestamp_seconds", "When the last indexing run finished.", "gauge")
        out.metric("note62d_watcher", "How changes of the vault are found (1 for the mode in use).", "gauge")
        out.metric(
            "note62d_encryption_unlistable_names",
            "Names of an encrypted-transport vault the clients cannot see (too long or not in NFC).", "gauge")
        for vault in vaults {
            let label = ["vault": vault.name]
            out.sample("note62d_vault_ready", label, vault.ready ? 1 : 0)
            out.sample("note62d_vault_failed", label, vault.failed ? 1 : 0)
            if let notes = vault.notes { out.sample("note62d_notes", label, Double(notes)) }
            if let tasks = vault.tasks { out.sample("note62d_tasks", label, Double(tasks)) }
            out.sample("note62d_index_runs_total", label, Double(vault.index.runs))
            out.sample("note62d_index_errors_total", label, Double(vault.index.errors))
            if let seconds = vault.index.lastSeconds {
                out.sample("note62d_index_last_duration_seconds", label, seconds)
            }
            if let success = vault.index.lastSuccess {
                out.sample(
                    "note62d_index_last_success_timestamp_seconds", label, success.timeIntervalSince1970.rounded())
            }
            out.sample("note62d_watcher", ["vault": vault.name, "mode": vault.index.watcher], 1)
            if let names = vault.index.unlistableNames {
                out.sample("note62d_encryption_unlistable_names", label, Double(names))
            }
        }
        return out.text
    }

    private struct Writer {
        var text = ""

        mutating func metric(_ name: String, _ help: String, _ type: String) {
            text += "# HELP \(name) \(help)\n# TYPE \(name) \(type)\n"
        }

        mutating func sample(_ name: String, _ labels: [String: String], _ value: Double) {
            text += name
            if !labels.isEmpty {
                text +=
                    "{"
                    + labels.keys.sorted().map { "\($0)=\"\(Self.escape(labels[$0] ?? ""))\"" }.joined(separator: ",")
                    + "}"
            }
            text += " " + Self.number(value) + "\n"
        }

        static func number(_ value: Double) -> String {
            value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value)
        }

        static func escape(_ value: String) -> String {
            var result = ""
            for character in value {
                switch character {
                case "\\": result += "\\\\"
                case "\"": result += "\\\""
                case "\n": result += "\\n"
                default: result.append(character)
                }
            }
            return result
        }
    }
}
