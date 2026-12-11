import Foundation

/// One server-sent event.
public struct SSEEvent: Sendable, Hashable {
    public var name: String?
    public var data: String
}

/// Incremental parser of a `text/event-stream` body. Chunks may end anywhere, also in the middle of a UTF-8
/// character: bytes are collected until a complete line is there and only then decoded.
public struct SSEParser: Sendable {
    private var buffer: [UInt8] = []
    private var name: String?
    private var dataLines: [String] = []
    private var sawCarriageReturn = false

    public init() {}

    /// Feeds a chunk and returns the events it completed.
    public mutating func feed(_ chunk: Data) -> [SSEEvent] {
        var events: [SSEEvent] = []
        for byte in chunk {
            // `\r\n` is one line end: the `\n` after a `\r` was already handled.
            if byte == 0x0A && sawCarriageReturn {
                sawCarriageReturn = false
                continue
            }
            sawCarriageReturn = byte == 0x0D
            if byte == 0x0A || byte == 0x0D {
                let line = String(bytes: buffer, encoding: .utf8) ?? ""
                buffer.removeAll(keepingCapacity: true)
                if let event = handle(line: line) { events.append(event) }
            } else {
                buffer.append(byte)
            }
        }
        return events
    }

    /// The end of the stream: an event without the closing empty line is dropped, as the SSE standard says.
    public mutating func finish() {
        buffer.removeAll()
        name = nil
        dataLines = []
    }

    private mutating func handle(line: String) -> SSEEvent? {
        if line.isEmpty {
            defer {
                name = nil
                dataLines = []
            }
            guard !dataLines.isEmpty else { return nil }
            return SSEEvent(name: name, data: dataLines.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring = ""
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = line[...]
        }
        switch field {
        case "event": name = String(value)
        case "data": dataLines.append(String(value))
        default: break
        }
        return nil
    }
}
