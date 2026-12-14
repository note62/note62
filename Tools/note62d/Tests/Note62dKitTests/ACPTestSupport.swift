import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Logging
import MCPKit
import NIOCore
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
        # `ask all|once|reject`: a `session/request_permission` with the options named, and what was answered.
        ask() {
          allow='{"kind":"allow_once","name":"Allow","optionId":"once"}'
          always='{"kind":"allow_always","name":"Always","optionId":"always"}'
          reject='{"kind":"reject_once","name":"No","optionId":"no"}'
          case "$1" in
            once) options="[$allow,$reject]" ;;
            reject) options="[$reject]" ;;
            *) options="[$allow,$always,$reject]" ;;
          esac
          reply "{\"id\":900,\"jsonrpc\":\"2.0\",\"method\":\"session/request_permission\",\"params\":{\"options\":$options,\"sessionId\":\"s1\",\"toolCall\":{\"title\":\"run\",\"toolCallId\":\"t1\"}}}"
          IFS= read -r answer
          out=$(printf '%s' "$answer" | sed -n 's/.*"optionId":"\([^"]*\)".*/\1/p')
        }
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
              ask) ask "$1" ;;
              askclosed) exec 0<&-; ask all ;;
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
        try await server.makeApplication().test(.live) { client in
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
    /// How many `session/request_permission` the server passed on to this client, and the option it answers them with.
    private(set) var permissionRequests = 0
    var answersPermissionWith = "no"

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

    /// The hello and the `configure`, as a client that follows the protocol sends it.
    func begin(access: String = "full", excluded: [String] = []) async throws {
        _ = try await next()
        let list = excluded.map { "\"\($0)\"" }.joined(separator: ",")
        try await send(#"{"event":"configure","access":"\#(access)","excludedFolders":[\#(list)]}"#)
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
            if message["method"]?.stringValue == "session/request_permission", let asked = message["id"] {
                permissionRequests += 1
                let answer: JSONValue = [
                    "jsonrpc": "2.0", "id": asked,
                    "result": ["outcome": ["outcome": "selected", "optionId": .string(answersPermissionWith)]],
                ]
                try await send(answer.serializedString())
            }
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
    version: String? = "1", _ body: @escaping @Sendable (AgentLink) async throws -> Void
) async throws -> UInt16? {
    var headers = HTTPFields()
    if let token { headers[.authorization] = "Bearer \(token)" }
    if let version { headers[HTTPField.Name("X-Note62-ACP")!] = version }
    if let agent { headers[HTTPField.Name("X-Note62-Agent")!] = agent }
    let frame = try await WebSocketClient.connect(
        url: "ws://localhost:\(port)\(path)",
        configuration: .init(maxFrameSize: 1 << 24 + 4096, additionalHeaders: headers),
        logger: Logger(label: "test")
    ) { inbound, outbound, _ in
        try await body(AgentLink(inbound, outbound))
    }
    return frame.map { UInt16(webSocketErrorCode: $0.closeCode) }
}

/// `connectAgent` for a connection that the server is expected to close at once (a refusal): returns the close code.
///
/// The WebSocket client library can lose a frame that arrives in the same read as the response to the upgrade and then
/// waits for a close that never comes. How often the two arrive together depends on how busy the machine is, so a
/// connection that stays silent for `attemptTimeout` is dropped and made again; only the retries fail the test. The
/// timeout is not a bound on the server: it is the time after which a lost frame is told from a slow one.
@discardableResult
func connectRefused(
    port: Int, token: String? = acpWriteSecret, agent: String? = nil, path: String = "/.note62d/acp",
    version: String? = "1", attempts: Int = 4, attemptTimeout: Duration = .seconds(5),
    _ body: @escaping @Sendable (AgentLink) async throws -> Void = { try await drain($0) }
) async throws -> UInt16? {
    enum Outcome: Sendable {
        case closed(UInt16?)
        case silent
    }
    for _ in 0..<attempts {
        let outcome = try await withThrowingTaskGroup(of: Outcome.self) { group in
            group.addTask {
                .closed(
                    try await connectAgent(
                        port: port, token: token, agent: agent, path: path, version: version, body))
            }
            group.addTask {
                try await Task.sleep(for: attemptTimeout)
                return .silent
            }
            defer { group.cancelAll() }
            return try await group.next() ?? .silent
        }
        if case .closed(let code) = outcome { return code }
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
