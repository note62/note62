import Foundation

// Shared plumbing of the providers other than Claude (OpenAI-compatible, Gemini): endpoint and key checks, the
// attempts with retries, and the reading of the response. The wire format is the only part that differs, and it
// lives in a `StreamAssembling` type of each provider.

/// Turns the events of a response stream into `ProviderEvent`s.
protocol StreamAssembling {
    /// Handles one server-sent event.
    mutating func handle(_ event: SSEEvent, redact key: String?) throws -> [ProviderEvent]
    /// The body has ended. Returns the closing events, or throws when the answer is incomplete.
    mutating func finish() throws -> [ProviderEvent]
}

enum ProviderEndpoint {
    /// Hosts that stay on this machine. Plain HTTP is allowed for them only: `localhost` (also with the root dot and
    /// in any case), `::1` (with or without brackets) and the dotted quads of `127.0.0.0/8` (without leading zeros). Short forms such as
    /// `127.1`, `0.0.0.0` and IPv4-mapped IPv6 addresses are not accepted.
    static func isLoopback(_ url: URL) -> Bool {
        var host = (url.host ?? "").lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        // A leading zero is refused: resolvers read such an octet as octal (`0127` is 87), so the host would differ
        // from the one this check saw.
        let values = octets.map { octet -> Int? in
            guard (1...3).contains(octet.count), octet.allSatisfy({ $0.isASCII && $0.isNumber }),
                octet == "0" || octet.first != "0"
            else { return nil }
            return Int(octet)
        }
        return values.allSatisfy { ($0 ?? 256) < 256 } && values[0] == 127
    }

    /// HTTPS, or HTTP to a loopback address (a local server or proxy); nothing else may carry a key.
    static func validate(_ url: URL) throws {
        let scheme = url.scheme?.lowercased()
        guard scheme == "https" || (scheme == "http" && isLoopback(url)), url.host?.isEmpty == false,
            url.user == nil, url.password == nil
        else { throw AgentError.insecureEndpoint }
    }

    /// `base` plus a relative path such as `v1/chat/completions` (no query, no way out of the base).
    static func url(_ base: URL, path: String) -> URL {
        path.split(separator: "/").reduce(base) { $0.appendingPathComponent(String($1)) }
    }
}

enum ProviderKey {
    /// The key from the store, trimmed. `nil` when there is none; throws when it cannot be used as a header value.
    static func load(from secrets: any SecretStore, account: String) async throws -> String? {
        let stored: String?
        do {
            stored = try await secrets.secret(for: account)
        } catch let error as AgentError {
            throw error
        } catch {
            throw AgentError.secretStore("The key could not be read.")
        }
        guard let key = stored?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        guard key.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else {
            throw AgentError.missingAPIKey
        }
        return key
    }
}

/// Sends one prepared request, repeats it when it fails in a way worth repeating (and nothing was delivered yet)
/// and feeds the stream to an assembler.
struct StreamingExchange: Sendable {
    let transport: any HTTPTransport
    let retry: RetryPolicy
    let sleep: @Sendable (TimeInterval) async throws -> Void
    /// The most a response stream may have in total; a longer one is broken (or hostile), not an answer.
    var maxStreamBytes = 16 * 1024 * 1024

    func run<Assembler: StreamAssembling>(
        _ http: HTTPRequest, redact key: String?, makeAssembler: () -> Assembler,
        deliver: (ProviderEvent) -> Void
    ) async throws {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            var delivered = false
            do {
                try await attemptOnce(http, redact: key, assembler: makeAssembler()) { event in
                    delivered = true
                    deliver(event)
                }
                return
            } catch let error as AgentError where error.isRetryable && !delivered {
                guard attempt < retry.maxAttempts else { throw error }
                try await sleep(retry.delay(afterAttempt: attempt, retryAfter: error.retryAfter))
                attempt += 1
            }
        }
    }

    private func attemptOnce<Assembler: StreamAssembling>(
        _ http: HTTPRequest, redact key: String?, assembler: Assembler, deliver: (ProviderEvent) -> Void
    ) async throws {
        var assembler = assembler
        let (head, body) = try await send(http)

        // A redirect is delivered as it is (the transport does not follow it, the key stays with the endpoint) and
        // is an error like any other non-success status.
        guard (200..<300).contains(head.statusCode) else {
            let data = try await errorBody(body)
            throw ProviderErrors.apiError(status: head.statusCode, headers: head.headers, body: data, redact: key)
        }

        var parser = SSEParser()
        try await readStream(body, parser: &parser, assembler: &assembler, redact: key, deliver: deliver)
        try Task.checkCancellation()
        parser.finish()
        for output in try assembler.finish() { deliver(output) }
    }

    private func send(_ http: HTTPRequest) async throws -> (HTTPResponseHead, AsyncThrowingStream<Data, any Error>) {
        do {
            return try await transport.send(http)
        } catch let error as AgentError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AgentError.network(String(describing: type(of: error)))
        }
    }

    /// The beginning of an error body (at most 64 KiB); a broken stream only shortens it.
    private func errorBody(_ body: AsyncThrowingStream<Data, any Error>) async throws -> Data {
        var data = Data()
        do {
            for try await chunk in body {
                data.append(chunk)
                if data.count > 64 * 1024 { break }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The status line is what counts.
        }
        return data
    }

    private func readStream<Assembler: StreamAssembling>(
        _ body: AsyncThrowingStream<Data, any Error>, parser: inout SSEParser, assembler: inout Assembler,
        redact key: String?, deliver: (ProviderEvent) -> Void
    ) async throws {
        var received = 0
        do {
            for try await chunk in body {
                try Task.checkCancellation()
                received += chunk.count
                guard received <= maxStreamBytes else {
                    throw AgentError.malformedResponse("The response is too large.")
                }
                for event in parser.feed(chunk) {
                    for output in try assembler.handle(event, redact: key) { deliver(output) }
                }
            }
        } catch let error as AgentError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AgentError.network(String(describing: type(of: error)))
        }
    }
}

enum ProviderErrors {
    /// Error body of OpenAI and Ollama (`{"error": {"message", "type", "code"}}`) and Gemini
    /// (`{"error": {"code", "message", "status"}}`).
    static func apiError(status: Int, headers: [String: String], body: Data, redact key: String?) -> AgentError {
        var type = "error"
        var message = "HTTP \(status)"
        if let error = JSONValue.parse(body)?["error"] {
            type = describe(error: error) ?? type
            message = error["message"]?.stringValue ?? message
        } else if let first = JSONValue.parse(body)?.arrayValue?.first?["error"] {
            // Gemini may wrap an error in an array.
            type = describe(error: first) ?? type
            message = first["message"]?.stringValue ?? message
        }
        let retryAfter = headers["retry-after"].flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
        return .api(status: status, type: clean(type, key), message: clean(message, key), retryAfter: retryAfter)
    }

    /// An error object of a stream (no HTTP status there): the status is guessed from the type.
    static func streamError(_ error: JSONValue?, redact key: String?) -> AgentError {
        let type = error.flatMap(describe(error:)) ?? "error"
        let lowered = type.lowercased()
        let status =
            error?["code"]?.intValue
            ?? (lowered.contains("rate") || lowered.contains("exhausted") || lowered.contains("overloaded")
                || lowered.contains("unavailable") ? 529 : 500)
        return .api(
            status: status, type: clean(type, key),
            message: clean(error?["message"]?.stringValue ?? "Stream error", key),
            retryAfter: nil)
    }

    private static func describe(error: JSONValue) -> String? {
        error["type"]?.stringValue ?? error["status"]?.stringValue ?? error["code"]?.stringValue
    }

    static func clean(_ message: String, _ key: String?) -> String {
        ClaudeProvider.clean(message, key)
    }
}

/// Runs the work of a provider in a task tied to the lifetime of the stream.
func providerStream(
    _ work: @escaping @Sendable (AsyncThrowingStream<ProviderEvent, any Error>.Continuation) async throws -> Void
) -> AsyncThrowingStream<ProviderEvent, any Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            do {
                try await work(continuation)
                continuation.finish()
            } catch is CancellationError {
                continuation.finish(throwing: AgentError.cancelled)
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

public let defaultProviderSleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
    try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
}
