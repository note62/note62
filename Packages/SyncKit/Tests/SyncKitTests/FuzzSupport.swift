import Foundation

@testable import SyncKit

/// Thread-safe deterministic randomness for the fuzz scenarios (all decisions come from one seed).
final class Roller: @unchecked Sendable {
    private let lock = NSLock()
    private var generator: SeededGenerator

    init(seed: UInt64) { generator = SeededGenerator(seed: seed) }

    /// A number in `0..<count`.
    func int(_ count: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return Int.random(in: 0..<count, using: &generator)
    }

    /// True with the given probability in percent.
    func chance(_ percent: Int) -> Bool { int(100) < percent }

    func pick<T>(_ items: [T]) -> T { items[int(items.count)] }
}

/// Everything users ever wrote, and what they removed themselves. Every text line `tNNNNNN` and every binary
/// content `BIN tNNNNNN` carries a unique token; sync must never lose a token the user did not remove.
final class Ledger: @unchecked Sendable {
    private let lock = NSLock()
    private var counter = 0
    private(set) var all: Set<String> = []
    private(set) var removed: Set<String> = []
    private var lines: [String] = []

    func newToken() -> String {
        lock.lock()
        defer { lock.unlock() }
        counter += 1
        let token = String(format: "t%06d", counter)
        all.insert(token)
        return token
    }

    func markRemoved(_ tokens: Set<String>) {
        lock.lock()
        removed.formUnion(tokens)
        lock.unlock()
    }

    func log(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var trace: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    static func tokens(in data: Data) -> Set<String> {
        var result: Set<String> = []
        for word in (String(bytes: data, encoding: .utf8) ?? "").split(whereSeparator: { $0 == "\n" || $0 == " " }) {
            if word.count == 7, word.first == "t", word.dropFirst().allSatisfy(\.isNumber) {
                result.insert(String(word))
            }
        }
        return result
    }
}

enum FuzzPaths {
    static let markdown = ["a.md", "Notes/b.md", "Notes/c.md", "Notes/Deep/d.md"]
    static let binary = ["img.png", "Files/x.pdf"]
    static func isMarkdown(_ path: String) -> Bool { path.hasSuffix(".md") }
}

/// What a user (or a client that is not under test) does to a set of files. The same functions serve local files
/// and the server, through `read`, `write` and `remove`.
struct FuzzUser {
    let ledger: Ledger
    let roller: Roller

    func randomPath() -> String { roller.pick(FuzzPaths.markdown + FuzzPaths.markdown + FuzzPaths.binary) }

    /// A new content for `path` derived from the `current` one (nil when the file does not exist).
    func edit(_ path: String, current: Data?) -> Data {
        guard FuzzPaths.isMarkdown(path) else {
            if let current { ledger.markRemoved(Ledger.tokens(in: current)) }
            return Data("BIN \(ledger.newToken())".utf8)
        }
        guard let current else { return Data("# \(path)\n\(ledger.newToken())\n".utf8) }
        var lines = (String(bytes: current, encoding: .utf8) ?? "").split(
            separator: "\n", omittingEmptySubsequences: false
        )
        .map(String.init)
        if lines.last == "" { lines.removeLast() }
        let tokenLines = lines.indices.filter { Ledger.tokens(in: Data(lines[$0].utf8)).isEmpty == false }
        switch roller.int(4) {
        case 0 where !tokenLines.isEmpty:  // user deletes a line
            let index = roller.pick(tokenLines)
            ledger.markRemoved(Ledger.tokens(in: Data(lines[index].utf8)))
            lines.remove(at: index)
        case 1 where !tokenLines.isEmpty:  // user rewrites a line
            let index = roller.pick(tokenLines)
            ledger.markRemoved(Ledger.tokens(in: Data(lines[index].utf8)))
            lines[index] = ledger.newToken()
        default:  // user inserts a line somewhere
            lines.insert(ledger.newToken(), at: roller.int(lines.count + 1))
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    func deleted(_ data: Data) { ledger.markRemoved(Ledger.tokens(in: data)) }
}
