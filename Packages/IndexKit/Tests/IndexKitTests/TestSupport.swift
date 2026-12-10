import Foundation
import GRDB
import VaultKit

@testable import IndexKit

/// A temporary vault with an index directory next to it.
final class TestVault {
    let root: URL
    let indexDirectory: URL
    private let base: URL
    var vault: Vault
    private var clock: Double = 1_700_000_000

    init(copying fixture: URL? = nil) throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("indexkit-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("vault", isDirectory: true)
        indexDirectory = base.appendingPathComponent("support/index", isDirectory: true)
        if let fixture {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: fixture, to: root)
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        vault = try Vault.open(at: root)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    /// `Fixtures/SampleVault` of the repository.
    static var sampleVault: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/SampleVault", isDirectory: true)
    }

    func openIndex() throws -> VaultIndex {
        try VaultIndex.open(vault: vault, directory: indexDirectory)
    }

    func path(_ relative: String) -> String { root.path + "/" + relative }

    /// Writes a file and gives it a distinct, increasing modification time, so that no edit goes unnoticed
    /// because of the resolution of the file system.
    func write(_ relative: String, _ text: String) throws {
        try writeData(relative, Data(text.utf8))
    }

    func writeData(_ relative: String, _ data: Data) throws {
        let url = URL(fileURLWithPath: path(relative))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        clock += 1
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: clock)], ofItemAtPath: url.path)
    }

    func remove(_ relative: String) throws {
        try FileManager.default.removeItem(atPath: path(relative))
    }

    func move(_ from: String, _ to: String) throws {
        let destination = URL(fileURLWithPath: path(to))
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: path(from), toPath: destination.path)
    }

    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path(relative)) }
}

/// A deterministic generator (SplitMix64) for the property test.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension VaultIndex {
    /// Everything the index knows, as comparable lines without row ids, note identities and task ids.
    func dump() async throws -> [String] {
        try await read { db in
            var lines: [String] = []
            func add(_ title: String, _ sql: String) throws {
                for row in try Row.fetchAll(db, sql: sql) {
                    let values = row.columnNames.map { name -> String in
                        let value: DatabaseValue = row[name]
                        return "\(value)"
                    }
                    lines.append("\(title) " + values.joined(separator: " | "))
                }
            }
            try add("note", "SELECT path, title, mtime, size, hash, frontmatter FROM notes ORDER BY path_key")
            try add("alias", "SELECT n.path, a.alias FROM aliases a JOIN notes n ON n.id = a.note_id ORDER BY 1, 2")
            try add(
                "heading",
                "SELECT n.path, h.ordinal, h.level, h.text, h.line FROM headings h JOIN notes n ON n.id = h.note_id ORDER BY 1, 2"
            )
            try add(
                "link",
                """
                SELECT n.path, l.ordinal, l.kind, l.target_raw, l.heading, l.block_id, l.line, t.path AS target,
                  l.target_attachment, l.ambiguous
                FROM links l JOIN notes n ON n.id = l.from_note LEFT JOIN notes t ON t.id = l.target_note ORDER BY 1, 2
                """)
            try add(
                "tag",
                "SELECT n.path, g.tag, g.name, g.line FROM tags g JOIN notes n ON n.id = g.note_id ORDER BY 1, 2, 3, 4"
            )
            try add(
                "task",
                """
                SELECT n.path, t.ordinal, t.line, t.status, t.text, t.due, t.has_time, t.priority, t.recurrence,
                  t.done_date, t.tags, t.block_id, t.source, t.parent_line, t.subtask_count, t.done_subtask_count
                FROM tasks t JOIN notes n ON n.id = t.note_id ORDER BY 1, 2
                """)
            try add("attachment", "SELECT path, size, mtime, kind FROM attachments ORDER BY path_key")
            try add("issue", "SELECT path, kind, message FROM issues ORDER BY path_key, kind")
            // Paths are spelled as the events or the folder walk spelled them (NFC or NFD): compare them in NFC.
            return lines.map { $0.precomposedStringWithCanonicalMapping }.sorted()
        }
    }

    func count(_ table: String) async throws -> Int {
        try await read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") ?? 0 }
    }

    func hasTimeFlags() async throws -> [Bool] {
        try await read { db in
            try Int.fetchAll(db, sql: "SELECT has_time FROM tasks ORDER BY line").map { $0 != 0 }
        }
    }
}
