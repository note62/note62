import Foundation

/// A bidirectional channel of JSON messages between the client and an agent (docs/08, "ACP klient").
///
/// A message is one JSON text. Stdio frames them as lines; a network transport (the future `note62-bridge` over
/// TCP or WebSocket) can frame them its own way. The protocol knows nothing about JSON-RPC.
public protocol ACPTransport: Sendable {
    /// The messages of the peer, in order, each without its line break. The stream finishes when the peer closes the
    /// channel (or the agent exits) and throws when reading fails. It has one consumer.
    var messages: AsyncThrowingStream<Data, any Error> { get }

    /// Sends one message. Throws when the channel is closed or broken.
    func send(_ message: Data) async throws

    /// Closes the sending side (an agent on stdio sees the end of its input) and finishes `messages`. Safe to call
    /// more than once.
    func close() async
}

/// Splits a byte stream into lines. A line is a message of the newline-delimited JSON framing of ACP over stdio.
struct LineFramer {
    private var buffer = Data()
    private var scanned = 0
    let maxLineBytes: Int

    init(maxLineBytes: Int) {
        self.maxLineBytes = maxLineBytes
    }

    /// Adds bytes and returns the lines completed by them (empty lines are skipped, a trailing `\r` is removed).
    /// - Throws: `ACPError.lineTooLong` when a line is longer than the limit.
    mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        var start = 0
        while let newline = nextNewline(from: max(start, scanned)) {
            var end = newline
            if end > start, buffer[buffer.startIndex + end - 1] == 0x0D { end -= 1 }
            if end - start > maxLineBytes { throw ACPError.lineTooLong(maxLineBytes) }
            if end > start { lines.append(buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + end))) }
            start = newline + 1
            scanned = start
        }
        if start > 0 {
            buffer = buffer.subdata(in: (buffer.startIndex + start)..<buffer.endIndex)
            scanned = 0
        } else {
            scanned = buffer.count
        }
        if buffer.count > maxLineBytes { throw ACPError.lineTooLong(maxLineBytes) }
        return lines
    }

    /// The last line, when the stream ended without a final line break.
    mutating func finish() -> Data? {
        var rest = buffer
        buffer = Data()
        scanned = 0
        if rest.last == 0x0D { rest.removeLast() }
        return rest.isEmpty ? nil : rest
    }

    private func nextNewline(from offset: Int) -> Int? {
        var index = buffer.startIndex + offset
        while index < buffer.endIndex {
            if buffer[index] == 0x0A { return index - buffer.startIndex }
            index += 1
        }
        return nil
    }
}

/// A transport over a pair of file handles: the standard output and input of an agent process, or two ends of
/// `Pipe`s (the tests). Messages are lines of UTF-8 JSON.
public final class PipeTransport: ACPTransport, @unchecked Sendable {
    public let messages: AsyncThrowingStream<Data, any Error>
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation
    private let output: FileHandle
    private let writeQueue = DispatchQueue(label: "note62.acp.pipe-writer")
    private let lock = NSLock()
    private var closed = false

    /// Writing to a pipe whose reader is gone raises `SIGPIPE`, which ends the process. The error of `write` is
    /// what the transport wants instead, so the signal is ignored once per process.
    private static let ignoreBrokenPipeSignal: Void = {
        _ = signal(SIGPIPE, SIG_IGN)
    }()

    /// - Parameters:
    ///   - input: where messages from the peer are read (the agent's standard output).
    ///   - output: where messages for the peer are written (the agent's standard input).
    ///   - maxLineBytes: a longer message ends the stream with `ACPError.lineTooLong`.
    public init(input: FileHandle, output: FileHandle, maxLineBytes: Int = 16 * 1_048_576) {
        _ = Self.ignoreBrokenPipeSignal
        self.output = output
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream(bufferingPolicy: .unbounded)
        messages = stream
        self.continuation = continuation
        let reader = Thread {
            var framer = LineFramer(maxLineBytes: maxLineBytes)
            do {
                while true {
                    let chunk = input.availableData
                    if chunk.isEmpty { break }
                    for line in try framer.append(chunk) { continuation.yield(line) }
                }
                if let last = framer.finish() { continuation.yield(last) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
            try? input.close()
        }
        reader.name = "note62.acp.pipe-reader"
        reader.stackSize = 512 * 1024
        reader.start()
    }

    public func send(_ message: Data) async throws {
        guard !message.contains(0x0A) else { throw ACPError.malformed("A message must not contain a line break.") }
        var line = message
        line.append(0x0A)
        let payload = line
        let isClosed = lock.withLock { closed }
        if isClosed { throw ACPError.disconnected("The transport is closed.") }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            writeQueue.async { [output] in
                do {
                    try output.write(contentsOf: payload)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: ACPError.disconnected("Writing to the agent failed."))
                }
            }
        }
    }

    public func close() async {
        let wasClosed = lock.withLock {
            let previous = closed
            closed = true
            return previous
        }
        guard !wasClosed else { return }
        // The handle is closed behind the queued writes, so a last message is not cut off. `close()` does not wait
        // for it: a write blocked on a full pipe (the agent does not read) would block the shutdown, and with it the
        // escalation to SIGTERM and SIGKILL of `ACPAgentProcess.terminate`. The blocked write fails when the peer
        // goes away, and the queue then closes the handle.
        writeQueue.async { [output] in try? output.close() }
        continuation.finish()
    }
}
