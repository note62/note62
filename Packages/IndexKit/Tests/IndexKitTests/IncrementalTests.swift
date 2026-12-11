import Foundation
import Testing
import VaultKit

@testable import IndexKit

/// Random edits of a vault: an index that follows the changes must be the same as one built from scratch.
private struct RandomVault {
    static let folders = ["", "A", "A/B", "C", "Čé"]
    static let names = ["Alfa", "Beta", "Gama", "Delta", "Úkol"]

    let env: TestVault
    var random: SeededGenerator

    private mutating func pick<T>(_ values: [T]) -> T { values.randomElement(using: &random)! }
    private mutating func number(_ range: Range<Int>) -> Int { Int.random(in: range, using: &random) }

    /// A note with links, tags, tasks and a frontmatter, chosen at random from a small set of building blocks.
    mutating func noteText(existing: [String]) -> String {
        var text = ""
        if Bool.random(using: &random) {
            let alias = pick(Self.names)
            text +=
                "---\ntitle: Titul \(number(0..<5))\ntags: [fm, \(alias.lowercased())]\naliases: [\(alias) alias]\n---\n"
        }
        for _ in 0..<number(1..<9) { text += line(existing: existing) }
        return text
    }

    private mutating func line(existing: [String]) -> String {
        switch number(0..<9) {
        case 0: return "# Nadpis \(number(0..<3))\n"
        case 1: return "Odkaz [[\(pick(Self.names))]] a [[\(pick(Self.names)) alias]].\n"
        case 2:
            let target = (existing.isEmpty ? "Alfa.md" : pick(existing)).replacingOccurrences(of: " ", with: "%20")
            return "Markdown [odkaz](\(pick(["", "../", "A/", "../A/"]))\(target))\n"
        case 3: return "Tag #\(pick(["kolo", "Kolo", "oblast/dilna", "údržba"])) v textu\n"
        case 4:
            let every = Bool.random(using: &random) ? " every week" : ""
            return "- [ ] \(pick(["Zavolat", "Koupit mléko", "Zálohovat"])) @2026-12-\(10 + number(0..<10))\(every)\n"
        case 5: return "- [x] Hotovo \(number(0..<3)) done:2026-12-01\n"
        case 6: return "Embed ![[\(pick(["img.png", "doc.pdf", "Alfa"]))]] ![x](\(pick(["img.png", "../img.png"])))\n"
        case 7: return "Žluťoučký kůň \(number(0..<4))\n"
        default: return "- [ ] Blok ^b\(number(0..<3))\n"
        }
    }

    mutating func randomNotePath() -> String {
        let folder = pick(Self.folders)
        let name = pick(Self.names) + ".md"
        return folder.isEmpty ? name : folder + "/" + name
    }

    /// One random change of the vault and the events a watcher would report for it.
    mutating func change() throws -> [VaultChange] {
        let files = try env.vault.scan().files.map(\.path).sorted()
        let notes = files.filter { $0.hasSuffix(".md") }
        let target = randomNotePath()
        switch number(0..<10) {
        case 0, 1, 2, 3:
            try env.write(target, noteText(existing: notes))
            return [.changed(target)]
        case 4:
            guard !notes.isEmpty else { return [] }
            let victim = pick(notes)
            try env.remove(victim)
            return [.changed(victim)]
        case 5:
            guard !notes.isEmpty else { return [] }
            let source = pick(notes)
            guard !env.exists(target) else { return [] }
            try env.move(source, target)
            return [.changed(source), .changed(target)]
        case 6:
            let source = pick(Array(Self.folders.dropFirst()))
            let destination = "Moved\(number(0..<3))/" + source
            guard env.exists(source), !env.exists(destination) else { return [] }
            try env.move(source, destination)
            return [.subtreeChanged(source), .subtreeChanged(destination)]
        case 7:
            let file = pick(["img.png", "A/img.png", "doc.pdf", "C/doc.pdf"])
            if env.exists(file), Bool.random(using: &random) {
                try env.remove(file)
            } else {
                try env.writeData(file, Data([UInt8.random(in: 0...255, using: &random)]))
            }
            return [.changed(file)]
        case 8:
            try env.writeData(target, Data([0x23, 0xC3, 0x28]))
            return [.changed(target)]
        default:
            // an edit that keeps the size
            guard !notes.isEmpty else { return [] }
            let source = pick(notes)
            guard let text = try? env.vault.readNote(at: source) else { return [] }
            try env.write(source, String(text.reversed()))
            return [.changed(source)]
        }
    }
}

struct IncrementalTests {
    private func randomRun(seed: UInt64, steps: Int) async throws {
        var generator = RandomVault(env: try TestVault(), random: SeededGenerator(state: seed))
        let env = generator.env
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        let references = TestVault.sibling(of: env)
        defer { try? FileManager.default.removeItem(at: references) }

        for step in 0..<steps {
            var events: [VaultChange] = []
            for _ in 0..<Int.random(in: 1...4, using: &generator.random) { events += try generator.change() }
            if Int.random(in: 0..<6, using: &generator.random) == 0 {
                try await indexer.sync()
            } else {
                if Int.random(in: 0..<8, using: &generator.random) == 0 { events.append(.rescan) }
                try await indexer.apply(events)
            }
            let reference = try VaultIndex.open(
                vault: env.vault, directory: references.appendingPathComponent("\(step)"))
            try await VaultIndexer(vault: env.vault, index: reference).sync()
            let incremental = try await index.dump()
            let rebuilt = try await reference.dump()
            if incremental != rebuilt {
                let different = zip(incremental, rebuilt).first { $0 != $1 }
                let message = "seed \(seed), step \(step): first difference \(String(describing: different))"
                Issue.record(Comment(rawValue: message))
                return
            }
        }
    }

    @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8] as [UInt64])
    func followingChangesEqualsRebuilding(seed: UInt64) async throws {
        try await randomRun(seed: seed, steps: 25)
    }

    @Test func rebuildAfterEraseEqualsFreshIndex() async throws {
        let env = try TestVault(copying: TestVault.sampleVault)
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
        let first = try await index.dump()
        try await index.erase()
        #expect(try await index.stats().notes == 0)
        try await indexer.sync()
        #expect(try await index.dump() == first)
    }

    @Test func deepSyncFindsAnEditThatKeepsMtimeAndSize() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try env.write("a.md", "# Alfa\n")
        try await indexer.sync()
        let url = URL(fileURLWithPath: env.path("a.md"))
        let stamp = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        try Data("# Beta\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        #expect(try await indexer.sync().updated == 0)
        #expect(try await index.note(atPath: "a.md")?.title == "Alfa")
        #expect(try await indexer.sync(deep: true).updated == 1)
        #expect(try await index.note(atPath: "a.md")?.title == "Beta")
    }

    @Test func aTouchedFileWithTheSameContentIsNotParsedAgain() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try env.write("a.md", "# Alfa\n- [ ] x\n")
        try await indexer.sync()
        let id = try await index.note(atPath: "a.md")?.id
        try env.write("a.md", "# Alfa\n- [ ] x\n")  // same content, new mtime
        let report = try await indexer.apply([.changed("a.md")])
        #expect(report.updated == 0)
        #expect(try await index.note(atPath: "a.md")?.id == id)
    }
}

extension TestVault {
    /// A new temporary folder for reference indexes.
    static func sibling(of vault: TestVault) -> URL {
        vault.root.deletingLastPathComponent().appendingPathComponent("reference-\(UUID().uuidString)")
    }
}
