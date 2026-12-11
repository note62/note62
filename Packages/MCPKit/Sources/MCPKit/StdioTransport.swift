import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The stdio transport of MCP: one JSON-RPC message per line (`\n`), no embedded line breaks, nothing but
/// messages on the output. The two ends are file handles, so the same code serves a process (`standardInput`,
/// `standardOutput`) and a pair of pipes in a test.
///
/// ``run(server:)`` returns when the input is closed (the way a client ends the session) and every running
/// request has been answered. Logging goes elsewhere (the standard error of the process), never to the output.
public final class StdioTransport: Sendable {
    private enum Event: Sendable {
        case line(Data)
        case oversize
    }

    private let input: FileHandle
    private let output: FileHandle
    private let maxLineBytes: Int

    public init(input: FileHandle, output: FileHandle, maxLineBytes: Int = MCPLimits().maxLineBytes) {
        self.input = input
        self.output = output
        self.maxLineBytes = maxLineBytes
    }

    public func run(server: MCPServer) async {
        let events = readEvents()
        let writer = LineWriter(output: output)
        // A discarding group frees every finished request at once; a plain group would keep them until the input ends.
        await withDiscardingTaskGroup { group in
            for await event in events {
                let pending: MCPServer.Pending
                switch event {
                case .line(let data): pending = await server.accept(line: data)
                case .oversize: pending = .response(await server.rejectOversizeLine())
                }
                switch pending {
                case .none: break
                case .response(let data): await writer.write(data)
                case .deferred(let task):
                    group.addTask {
                        if let data = await task.value { await writer.write(data) }
                    }
                }
            }
        }
    }

    /// Reads the input on its own thread (a read blocks and cannot be cancelled) and cuts it into lines.
    private func readEvents() -> AsyncStream<Event> {
        let descriptor = input.fileDescriptor
        let limit = maxLineBytes
        return AsyncStream { continuation in
            let thread = Thread {
                var buffer = [UInt8](repeating: 0, count: 65_536)
                var line = Data()
                var discarding = false
                while true {
                    let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
                    if count < 0 && errno == EINTR { continue }
                    if count <= 0 { break }
                    for byte in buffer[0..<count] {
                        if byte == 0x0A {
                            if discarding {
                                continuation.yield(.oversize)
                            } else if !line.isEmpty {
                                continuation.yield(.line(line))
                            }
                            line.removeAll(keepingCapacity: true)
                            discarding = false
                        } else if !discarding {
                            line.append(byte)
                            if line.count > limit {
                                line.removeAll()
                                discarding = true
                            }
                        }
                    }
                }
                if !discarding && !line.isEmpty { continuation.yield(.line(line)) }
                continuation.finish()
            }
            thread.stackSize = 1 << 20
            thread.start()
        }
    }
}

/// Writes whole lines; an actor so that two responses never interleave.
private actor LineWriter {
    private let output: FileHandle
    private var broken = false

    init(output: FileHandle) {
        self.output = output
    }

    func write(_ message: Data) {
        guard !broken else { return }
        do {
            try output.write(contentsOf: message + Data([0x0A]))
        } catch {
            broken = true
        }
    }
}
