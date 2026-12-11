import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum LoopbackListenerError: Error, Sendable, Equatable {
    /// The port is taken or not allowed.
    case cannotListen(port: UInt16, reason: String)
}

/// A minimal HTTP/1.1 server on `127.0.0.1` and nothing else: the socket is bound to the loopback address
/// itself, so a request from another machine cannot reach it, whatever the firewall says. Each connection
/// carries one request and is closed (`Connection: close`); the work is done by the `handler`.
///
/// It exists for the MCP server of the app (docs/08), where a sandboxed app cannot hand a pipe to the agent. It
/// is not a general web server: no TLS, no chunked bodies, no keep-alive, and limits everywhere (header and body
/// size, time to send a request, number of connections).
public final class LoopbackHTTPListener: @unchecked Sendable {
    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    /// The loopback address the socket is bound to.
    public static let host = "127.0.0.1"

    private let requestedPort: UInt16
    private let handler: Handler
    private let maxHeaderBytes = 16 * 1024
    private let maxBodyBytes: Int
    private let maxConnections = 16
    private let requestTimeoutSeconds: Int

    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var connections = 0
    private var loopExit: DispatchSemaphore?

    /// - Parameters:
    ///   - port: `0` lets the system pick a free port (tests).
    ///   - requestTimeoutSeconds: The time a client has for sending the whole request (head and body), not for
    ///     each read: a client that sends a byte every few seconds (slowloris) would hold a connection forever.
    public init(
        port: UInt16, maxBodyBytes: Int = MCPLimits().maxLineBytes, requestTimeoutSeconds: Int = 10,
        handler: @escaping Handler
    ) {
        requestedPort = port
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.maxBodyBytes = maxBodyBytes
        self.handler = handler
    }

    deinit { stop() }

    /// The port the listener accepts on, `nil` when it is not running.
    public var port: UInt16? { lock.withLock { descriptor >= 0 ? boundAddress(descriptor)?.port : nil } }

    /// The address the socket is bound to, read back from the system (tests check it is the loopback).
    public var address: (host: String, port: UInt16)? {
        lock.withLock { descriptor >= 0 ? boundAddress(descriptor) : nil }
    }

    /// Starts accepting; returns the port.
    @discardableResult
    public func start() throws -> UInt16 {
        let started: UInt16? = lock.withLock {
            descriptor >= 0 ? boundAddress(descriptor)?.port : nil
        }
        if let started { return started }
        let fd = socket(AF_INET, Self.streamType, 0)
        guard fd >= 0 else { throw LoopbackListenerError.cannotListen(port: requestedPort, reason: Self.errnoText()) }
        var enable: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &enable, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = requestedPort.bigEndian
        address.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            let reason = Self.errnoText()
            close(fd)
            throw LoopbackListenerError.cannotListen(port: requestedPort, reason: reason)
        }
        guard let actual = boundAddress(fd)?.port else {
            close(fd)
            throw LoopbackListenerError.cannotListen(port: requestedPort, reason: "No local address.")
        }
        let exited = DispatchSemaphore(value: 0)
        lock.withLock {
            descriptor = fd
            loopExit = exited
        }
        let thread = Thread { [self] in
            acceptLoop(fd)
            exited.signal()
        }
        thread.name = "note62.mcp.accept"
        thread.stackSize = 1 << 20
        thread.start()
        return actual
    }

    /// Stops accepting and returns once the port is released, so the listener (or another one) can start on the
    /// same port at once. Requests that are running finish.
    public func stop() {
        let exited = lock.withLock { () -> DispatchSemaphore? in
            descriptor = -1
            defer { loopExit = nil }
            return loopExit
        }
        _ = exited?.wait(timeout: .now() + 2)
    }

    // MARK: Accepting

    /// False once `stop()` was called (and for the old loop when the listener was started again).
    private func isActive(_ fd: Int32) -> Bool { lock.withLock { descriptor == fd } }

    private func acceptLoop(_ fd: Int32) {
        // `poll` with a timeout, so that `stop()` is noticed without closing a descriptor another thread waits on.
        while isActive(fd) {
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&item, 1, 100)
            if ready < 0 && errno != EINTR { break }
            guard ready > 0, isActive(fd) else { continue }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            guard reserveConnection() else {
                close(client)
                continue
            }
            let thread = Thread { [self] in
                serve(client)
                releaseConnection()
            }
            thread.name = "note62.mcp.connection"
            thread.stackSize = 1 << 20
            thread.start()
        }
        close(fd)
    }

    private func reserveConnection() -> Bool {
        lock.withLock {
            guard connections < maxConnections else { return false }
            connections += 1
            return true
        }
    }

    private func releaseConnection() {
        lock.withLock { connections -= 1 }
    }

    // MARK: One connection

    private func serve(_ client: Int32) {
        defer { close(client) }
        Self.noSigpipe(client)
        var timeout = timeval(tv_sec: requestTimeoutSeconds, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let localPort = boundAddress(client)?.port ?? 0
        let response: HTTPResponse
        switch readRequest(client, localPort: localPort) {
        case .success(let request): response = runHandler(request)
        case .failure(let failure): response = failure.response
        }
        write(response, to: client)
    }

    private func runHandler(_ request: HTTPRequest) -> HTTPResponse {
        let box = ResponseBox()
        let done = DispatchSemaphore(value: 0)
        let handler = handler
        Task.detached {
            box.value = await handler(request)
            done.signal()
        }
        done.wait()
        return box.value ?? .text(500, "Internal error.")
    }

    private struct RequestFailure: Error {
        var response: HTTPResponse
    }

    private func readRequest(_ client: Int32, localPort: UInt16) -> Result<HTTPRequest, RequestFailure> {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(requestTimeoutSeconds) * 1_000_000_000
        var buffer = Data()
        let terminator = Data("\r\n\r\n".utf8)
        var headEnd: Range<Data.Index>?
        while headEnd == nil {
            if buffer.count > maxHeaderBytes {
                return .failure(RequestFailure(response: .text(431, "Headers too large.")))
            }
            guard let chunk = receive(client, deadline: deadline) else {
                return .failure(Self.incomplete("Incomplete request.", deadline: deadline))
            }
            buffer.append(chunk)
            headEnd = buffer.range(of: terminator)
        }
        guard let headEnd, headEnd.lowerBound - buffer.startIndex <= maxHeaderBytes else {
            return .failure(RequestFailure(response: .text(431, "Headers too large.")))
        }
        guard let head = String(data: buffer[buffer.startIndex..<headEnd.lowerBound], encoding: .utf8)
        else { return .failure(RequestFailure(response: .text(400, "Bad request."))) }
        let parsed: ParsedHead
        switch parseHead(head) {
        case .success(let value): parsed = value
        case .failure(let failure): return .failure(failure)
        }
        let headers = parsed.headers
        var length = 0
        if let value = headers["content-length"] {
            guard let parsed = Int(value), parsed >= 0 else {
                return .failure(RequestFailure(response: .text(400, "Bad Content-Length.")))
            }
            length = parsed
        } else if parsed.method == "POST" {
            return .failure(RequestFailure(response: .text(411, "Content-Length is required.")))
        }
        guard length <= maxBodyBytes else {
            return .failure(RequestFailure(response: .text(413, "The body is too large.")))
        }
        var body = Data(buffer[headEnd.upperBound...])
        if body.count < length, headers["expect"]?.lowercased() == "100-continue" {
            write(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), to: client)
        }
        while body.count < length {
            guard let chunk = receive(client, deadline: deadline) else {
                return .failure(Self.incomplete("Incomplete body.", deadline: deadline))
            }
            body.append(chunk)
            if body.count > maxBodyBytes {
                return .failure(RequestFailure(response: .text(413, "The body is too large.")))
            }
        }
        return .success(
            HTTPRequest(
                method: parsed.method, target: parsed.target, headers: headers,
                body: body.prefix(length), localPort: localPort))
    }

    private struct ParsedHead {
        var method: String
        var target: String
        var headers: [String: String]
    }

    private func parseHead(_ head: String) -> Result<ParsedHead, RequestFailure> {
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else {
            return .failure(RequestFailure(response: .text(400, "Bad request line.")))
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else {
                return .failure(RequestFailure(response: .text(400, "Bad header.")))
            }
            let name = line[..<colon].lowercased()
            // A repeated header could smuggle a second Host or Authorization past a check; refuse it.
            guard headers[name] == nil else {
                return .failure(RequestFailure(response: .text(400, "Repeated header: \(name).")))
            }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil {
            return .failure(RequestFailure(response: .text(501, "Chunked bodies are not supported.")))
        }
        return .success(ParsedHead(method: String(requestLine[0]), target: String(requestLine[1]), headers: headers))
    }

    private static func incomplete(_ message: String, deadline: UInt64) -> RequestFailure {
        let late = DispatchTime.now().uptimeNanoseconds >= deadline
        return RequestFailure(response: .text(late ? 408 : 400, late ? "The request took too long." : message))
    }

    /// One read that waits at most until `deadline` (uptime nanoseconds); `nil` at the end of the stream, on an
    /// error and when the time is over.
    private func receive(_ client: Int32, deadline: UInt64) -> Data? {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return nil }
            let left = deadline - now
            var timeout = timeval(
                tv_sec: Int(left / 1_000_000_000), tv_usec: suseconds_t((left % 1_000_000_000) / 1_000))
            if timeout.tv_sec == 0 && timeout.tv_usec == 0 { timeout.tv_usec = 1 }
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let count = chunk.withUnsafeMutableBytes { recv(client, $0.baseAddress, $0.count, 0) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            return Data(chunk[0..<count])
        }
    }

    private func write(_ response: HTTPResponse, to client: Int32) {
        var head = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n"
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        headers["Connection"] = "close"
        headers["Cache-Control"] = "no-store"
        for (name, value) in headers.sorted(by: { $0.key < $1.key })
        where !value.contains("\r") && !value.contains("\n") {
            head += "\(name): \(value)\r\n"
        }
        write(Data(head.utf8) + Data("\r\n".utf8) + response.body, to: client)
    }

    private func write(_ data: Data, to client: Int32) {
        var sent = 0
        data.withUnsafeBytes { raw in
            while sent < raw.count {
                let count = send(client, raw.baseAddress! + sent, raw.count - sent, Self.sendFlags)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { return }
                sent += count
            }
        }
    }

    // MARK: Platform details

    private func boundAddress(_ fd: Int32) -> (host: String, port: UInt16)? {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard result == 0 else { return nil }
        let ip = UInt32(bigEndian: address.sin_addr.s_addr)
        let host = "\(ip >> 24).\((ip >> 16) & 0xFF).\((ip >> 8) & 0xFF).\(ip & 0xFF)"
        return (host, UInt16(bigEndian: address.sin_port))
    }

    private static var streamType: Int32 {
        #if canImport(Darwin)
        SOCK_STREAM
        #else
        Int32(SOCK_STREAM.rawValue)
        #endif
    }

    private static var sendFlags: Int32 {
        #if canImport(Darwin)
        0
        #else
        Int32(MSG_NOSIGNAL)
        #endif
    }

    private static func noSigpipe(_ fd: Int32) {
        #if canImport(Darwin)
        var enable: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enable, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    private static func errnoText() -> String { String(cString: strerror(errno)) }

    private static let reasons: [Int: String] = [
        100: "Continue", 200: "OK", 202: "Accepted", 204: "No Content", 400: "Bad Request", 401: "Unauthorized",
        403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 408: "Request Timeout", 411: "Length Required",
        413: "Content Too Large", 415: "Unsupported Media Type", 431: "Request Header Fields Too Large",
        501: "Not Implemented", 503: "Service Unavailable",
    ]

    private static func reason(_ status: Int) -> String { reasons[status] ?? "Error" }
}

private final class ResponseBox: @unchecked Sendable {
    var value: HTTPResponse?
}
