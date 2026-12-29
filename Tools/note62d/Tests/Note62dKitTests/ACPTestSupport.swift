import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Logging
import MCPKit
import NIOCore
import NIOPosix
import WSClient

@testable import Note62dKit

let acpWriteSecret = "acp-write-secret-0123456789abcdef"
let acpReadSecret = "acp-read-secret-0123456789abcdef"

// swiftlint:disable line_length
/// A small agent for the tests: a shell script that answers the few messages of ACP the tests use and does what a prompt
/// says (`list`, `cat`, `has`, `write`, `delete`, `link`, `env`, `pid`, `spawn`). Written for a plain POSIX shell, which every
/// system has, and for the compact JSON with sorted keys that the server writes.
enum FakeAgent {
    static let script = #"""
        #!/bin/sh
        # The first argument is a mode: `ignore-term` makes the agent ignore SIGTERM.
        mode=$1
        [ "$mode" = "ignore-term" ] && trap '' TERM
        echo "diagnostics of the agent" >&2
        reply() { printf '%s\n' "$1"; }
        update() { printf '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"content":{"text":"%s","type":"text"},"sessionUpdate":"agent_message_chunk"}}}\n' "$1"; }
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/^{"id":\([0-9]*\),.*/\1/p')
          case "$line" in
          *'"method":"initialize"'*)
            reply "{\"id\":$id,\"jsonrpc\":\"2.0\",\"result\":{\"agentInfo\":{\"name\":\"fake\",\"version\":\"1\"},\"protocolVersion\":1}}" ;;
          *'"method":"session/new"'*)
            cwd=$(printf '%s' "$line" | sed -n 's/.*"cwd":"\([^"]*\)".*/\1/p')
            servers=$(printf '%s' "$line" | sed -n 's/.*"mcpServers":\(\[[^]]*\]\).*/\1/p')
            reply "{\"id\":$id,\"jsonrpc\":\"2.0\",\"result\":{\"_meta\":{\"cwd\":\"$cwd\",\"mcpServers\":\"$servers\",\"pwd\":\"$(pwd -P)\"},\"sessionId\":\"s1\"}}" ;;
          *'"method":"session/prompt"'*)
            text=$(printf '%s' "$line" | sed -n 's/.*"text":"\([^"]*\)".*/\1/p')
            set -- $text
            cmd=$1
            shift
            out=""
            case "$cmd" in
              list) out=$(find . -type f | sed 's|^\./||' | sort | tr '\n' ',') ;;
              cat) out=$(cat "$1" 2>&1 | tr '\n' '~') ;;
              has) if [ -e "$1" ] || [ -L "$1" ]; then out=present; else out=absent; fi ;;
              write) path=$1; shift; mkdir -p "$(dirname "$path")"; printf '%s\n' "$*" > "$path"; out=done ;;
              delete) rm -f "$1"; out=done ;;
              link) ln -s "$1" "$2"; out=done ;;
              env) out=$(env | cut -d= -f1 | sort | tr '\n' ',') ;;
              pid) printf '%s' "$$" > "$1"; out=pid ;;
              spawn) sleep 300 & printf '%s' "$!" > "$1"; out=spawned ;;
              chmod) chmod "$1" "$2"; out=done ;;
              mkfifo) mkfifo "$1"; out=done ;;
              hardlink) ln "$1" "$2"; out=done ;;
              rmrf) rm -rf "$1"; out=done ;;
              swapdir) rm -rf "$1"; ln -s "$2" "$1"; out=done ;;
              many) mkdir -p "$(dirname "$1")"; i=0; while [ $i -lt "$2" ]; do printf 'text %s\n' "$i" > "$1$i$3"; i=$((i+1)); done; out=done ;;
              late) ( while [ ! -e "$3" ]; do sleep 0.05; done; printf late > "$1"; : > "$2" ) > /dev/null 2>&1 & out=started ;;
              fds) n=3; while [ $n -lt 4096 ]; do [ -e /dev/fd/$n ] && out="$out$n,"; n=$((n+1)); done ;;
              stderr) head -c "$1" /dev/zero | tr '\0' 'e' >&2; echo >&2; out=done ;;
            esac
            update "$out"
            reply "{\"id\":$id,\"jsonrpc\":\"2.0\",\"result\":{\"stopReason\":\"end_turn\"}}" ;;
          esac
        done
        # With `ignore-term` the agent does not even end when its input is closed: only SIGKILL ends it.
        [ "$mode" = "ignore-term" ] && while :; do sleep 1; done
        """#

    // swiftlint:enable line_length

    /// Writes the script into a new folder and returns its path.
    static func install(into folder: URL) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("fake-agent.sh")
        try Data(script.utf8).write(to: url)
        return url.path
    }
}

extension Env {
    /// A server that offers the fake agent. `acp` changes the configuration of the agents further.
    static func withAgent(
        mode: String? = nil, adjust: @escaping (inout ServerConfiguration) -> Void = { _ in },
        log: @escaping @Sendable (String) -> Void = { _ in }, hooks: NoteServer.Hooks = NoteServer.Hooks()
    ) async throws -> Env {
        let scripts = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "note62d-agent-\(UUID().uuidString)", isDirectory: true)
        let script = try FakeAgent.install(into: scripts)
        return try await Env(
            adjust: { configuration in
                configuration.tokens.append(
                    AccessToken(name: "agent-writer", secret: acpWriteSecret, permission: .write, scopes: [.acp]))
                configuration.tokens.append(
                    AccessToken(name: "agent-reader", secret: acpReadSecret, permission: .read, scopes: [.acp]))
                configuration.acp.agents = [
                    ACPAgentConfiguration(
                        name: "fake", command: "/bin/sh", arguments: [script] + (mode.map { [$0] } ?? []))
                ]
                let base = URL(fileURLWithPath: configuration.vaultPath).deletingLastPathComponent()
                configuration.acp.workDirectory = base.appendingPathComponent("work", isDirectory: true).path
                configuration.acp.terminateGrace = 1
                // The fake agent reads `mcpServers` with sed: the tools of the server have their own tests.
                configuration.acp.tools = false
                adjust(&configuration)
            }, log: log, hooks: hooks)
    }

    var workFolder: URL { base.appendingPathComponent("work", isDirectory: true) }

    /// The names of the working copies that exist now.
    var workingCopies: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: workFolder.path)) ?? []).filter {
            $0.hasPrefix(ACPWorkingCopy.folderPrefix)
        }
    }

    /// Waits until every session has ended and the working copies are gone.
    func sessionsEnded() async throws {
        try await eventually(seconds: 20, "the sessions did not end") {
            server.agents.activeSessions == 0 && workingCopies.isEmpty
        }
    }

    /// Runs `body` with the server listening on a port.
    func live(_ body: @escaping @Sendable (Int) async throws -> Void) async throws {
        try await server.makeApplication().testLive { client in
            guard let port = client.port else { throw TestFailure("the server has no port") }
            try await body(port)
        }
    }
}

/// What a connection to the agent saw: the messages and the code with which the server closed it.
struct AgentSession {
    var messages: [String] = []
    var closeCode: UInt16?
}

/// One open connection to the remote agent, as the app's client uses it.
final class AgentLink: @unchecked Sendable {
    let outbound: WebSocketOutboundWriter
    private var iterator: WebSocketInboundMessageStream.AsyncIterator
    private var nextID = 1

    init(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) {
        self.outbound = outbound
        iterator = inbound.messages(maxSize: 32 * 1_048_576).makeAsyncIterator()
    }

    func send(_ text: String) async throws { try await outbound.write(.text(text)) }

    /// The next text message, nil when the server closed the connection.
    func next() async throws -> String? {
        while let message = try await iterator.next() {
            if case .text(let text) = message { return text }
        }
        return nil
    }

    func json() async throws -> JSONValue? {
        guard let text = try await next() else { return nil }
        return JSONValue.parse(Data(text.utf8))
    }

    /// The hello and the `configure`. A current client sends neither a level nor folders; `permission` and `excluded`
    /// are what an older client still sends, which the server has to ignore.
    func begin(permission: String? = nil, excluded: [String]? = nil) async throws {
        _ = try await next()
        var fields = [#""event":"configure""#]
        if let permission { fields.append(#""permission":"\#(permission)""#) }
        if let excluded {
            let list = excluded.map { "\"\($0)\"" }.joined(separator: ",")
            fields.append(#""excludedFolders":[\#(list)]"#)
        }
        try await send("{" + fields.joined(separator: ",") + "}")
    }

    /// Sends a request and reads until its response; the `session/update` texts that came before are returned too.
    @discardableResult
    func request(_ method: String, _ params: String = "{}") async throws -> (result: JSONValue?, texts: [String]) {
        let id = nextID
        nextID += 1
        try await send(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#)
        var texts: [String] = []
        while let message = try await json() {
            if let text = message["params"]?["update"]?["content"]?["text"]?.stringValue { texts.append(text) }
            if message["id"]?.intValue == id { return (message["result"], texts) }
        }
        return (nil, texts)
    }

    /// `initialize` and `session/new`: the session is ready and the answer holds what the agent saw.
    @discardableResult
    func open() async throws -> JSONValue? {
        try await request("initialize", #"{"protocolVersion":1}"#)
        let created = try await request("session/new", #"{"cwd":"/","mcpServers":[]}"#)
        return created.result
    }

    /// A prompt for the fake agent; the text of its answer.
    func prompt(_ text: String) async throws -> String {
        let result = try await request(
            "session/prompt", #"{"sessionId":"s1","prompt":[{"type":"text","text":"\#(text)"}]}"#)
        return result.texts.joined()
    }
}

/// Reads until the server closes the connection (so its close code is seen).
func drain(_ link: AgentLink) async throws {
    while try await link.next() != nil {}
}

/// Connects to the agent of the server and runs `body`; returns what the server closed the connection with.
@discardableResult
func connectAgent(
    port: Int, token: String? = acpWriteSecret, agent: String? = nil, path: String = "/.note62d/acp",
    version: String? = "1", on group: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
    _ body: @escaping @Sendable (AgentLink) async throws -> Void
) async throws -> UInt16? {
    var headers = HTTPFields()
    if let token { headers[.authorization] = "Bearer \(token)" }
    if let version { headers[HTTPField.Name("X-Note62-ACP")!] = version }
    if let agent { headers[HTTPField.Name("X-Note62-Agent")!] = agent }
    let frame = try await WebSocketClient.connect(
        url: "ws://localhost:\(port)\(path)",
        configuration: .init(maxFrameSize: 1 << 24 + 4096, additionalHeaders: headers),
        eventLoopGroup: group,
        logger: Logger(label: "test")
    ) { inbound, outbound, _ in
        try await body(AgentLink(inbound, outbound))
    }
    return frame.map { UInt16(webSocketErrorCode: $0.closeCode) }
}

/// `connectAgent` for a connection that the server is expected to close at once (a refusal): returns the close code.
@discardableResult
func connectRefused(
    port: Int, token: String? = acpWriteSecret, agent: String? = nil, path: String = "/.note62d/acp",
    version: String? = "1", attempts: Int = 4, on group: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
    _ body: @escaping @Sendable (AgentLink) async throws -> Void = { try await drain($0) }
) async throws -> UInt16? {
    try await untilClosed(attempts: attempts) {
        try await connectAgent(
            port: port, token: token, agent: agent, path: path, version: version, on: group, body)
    }
}

/// Runs `connect`, a connection that the server closes by itself soon after the upgrade, and makes it again when it
/// does not end.
///
/// The WebSocket client library never learns about the end of a connection that comes while it takes up the WebSocket
/// (`RefusedConnectionTests`), and then waits for it for ever. Whether the end comes that early depends on how busy
/// the machine is, so a connection that stays silent for `attemptTimeout` is dropped and made again; only the retries
/// fail the test. The timeout is not a bound on the server: it is the time after which a missed end is told from a
/// slow one. A dropped attempt reads the end of its messages.
func untilClosed<Closed: Sendable>(
    attempts: Int = 4, attemptTimeout: Duration = .seconds(5), _ connect: @escaping @Sendable () async throws -> Closed
) async throws -> Closed {
    for _ in 0..<attempts {
        let closed = try await withThrowingTaskGroup(of: Closed?.self) { group in
            group.addTask { try await connect() }
            group.addTask {
                try await Task.sleep(for: attemptTimeout)
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
        if let closed { return closed }
    }
    throw TestFailure("the server did not close the refused connection in \(attempts) attempts")
}

/// Every file of the vault but its metadata, by path.
func vaultFiles(_ root: URL) -> [String: Data] {
    var found: [String: Data] = [:]
    let base = root.path + "/"
    guard let walker = FileManager.default.enumerator(atPath: root.path) else { return found }
    for case let path as String in walker where !path.hasPrefix(".note62") {
        var isDirectory: ObjCBool = false
        let full = base + path
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory), !isDirectory.boolValue else {
            continue
        }
        found[path] = FileManager.default.contents(atPath: full)
    }
    return found
}

/// Collects what a test's server writes to its log (the lines, never more than the server wrote).
final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [String] = []

    func add(_ line: String) { lock.withLock { collected.append(line) } }
    var lines: [String] { lock.withLock { collected } }
}

struct TestFailure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}
