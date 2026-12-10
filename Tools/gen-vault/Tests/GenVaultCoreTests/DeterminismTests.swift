import Foundation
import Testing

@testable import GenVaultCore

@Suite struct DeterminismTests {
    private func run(count: Int, seed: UInt64) -> (GenerationResult, [String: Data]) {
        var files: [String: Data] = [:]
        let result = VaultGenerator.generate(count: count, seed: seed) { files[$0] = $1 }
        return (result, files)
    }

    @Test func sameSeedGivesSameTree() {
        let (a, filesA) = run(count: 400, seed: 1)
        let (b, filesB) = run(count: 400, seed: 1)
        #expect(a == b)
        #expect(filesA == filesB)
    }

    @Test func differentSeedGivesDifferentTree() {
        let (a, _) = run(count: 400, seed: 1)
        let (b, _) = run(count: 400, seed: 2)
        #expect(a.treeHash != b.treeHash)
    }

    @Test func producesRequestedNoteCount() {
        let (result, files) = run(count: 400, seed: 7)
        #expect(result.noteCount == 400)
        #expect(files.keys.filter { $0.hasSuffix(".md") }.count == 400)
        #expect(result.unresolvedLinkCount > 0)
        #expect(result.taskCount > 0)
        #expect(result.attachmentCount > 0)
    }

    @Test func smallCountsDoNotCrash() {
        for count in 0...5 { _ = run(count: count, seed: 3) }
    }

    @Test func dayArithmeticRoundTrips() {
        let day = Day(year: 2026, month: 12, day: 10)
        #expect(Day(ordinal: day.ordinal) == day)
        #expect(day.adding(days: 22).iso == "2027-01-01")
        #expect(Day(year: 2028, month: 2, day: 29).adding(days: 1).iso == "2028-03-01")
    }

    /// Spočítá odkazy přímo z vygenerovaných souborů a porovná je s hlášenými počty.
    @Test func reportedLinkCountsMatchContent() throws {
        let (result, files) = run(count: 400, seed: 1)
        var byPath: [String: String] = [:]  // cesta bez .md (malými písmeny) -> obsah
        var byTitle: [String: [String]] = [:]  // název (malými písmeny) -> obsahy
        for (path, data) in files where path.hasSuffix(".md") {
            let text = String(bytes: data, encoding: .utf8) ?? ""
            let stem = String(path.dropLast(3))
            byPath[stem.lowercased()] = text
            let title = String(stem.split(separator: "/").last ?? "")
            byTitle[title.lowercased(), default: []].append(text)
        }
        func hasFragment(_ text: String, _ fragment: String) -> Bool {
            if fragment.hasPrefix("^") { return text.contains(" " + fragment + "\n") || text.hasSuffix(" " + fragment) }
            return text.split(separator: "\n").contains {
                $0.hasPrefix("#") && $0.drop(while: { $0 == "#" }).dropFirst() == Substring(fragment)
            }
        }

        var total = 0
        var unresolved = 0
        var unresolvedFragment = 0
        let wiki = try Regex(#"(!?)\[\[([^\]]*)\]\]"#)
        let markdown = try Regex(#"(!?)\[[^\]\[]*\]\(([^)]*)\)"#)
        for (path, data) in files where path.hasSuffix(".md") {
            let text = String(bytes: data, encoding: .utf8) ?? ""
            total += text.matches(of: markdown).filter { ($0.output[1].substring ?? "").isEmpty }.count
            for match in text.matches(of: wiki) {
                if !(match.output[1].substring ?? "").isEmpty { continue }
                total += 1
                var target = String(match.output[2].substring ?? "")
                if let bar = target.firstIndex(of: "|") { target = String(target[..<bar]) }
                var fragment: String?
                if let hash = target.firstIndex(of: "#") {
                    fragment = String(target[target.index(after: hash)...])
                    target = String(target[..<hash])
                }
                let candidates: [String]
                if target.contains("/") {
                    candidates = byPath[target.lowercased()].map { [$0] } ?? []
                } else {
                    candidates = byTitle[target.lowercased()] ?? []
                }
                if candidates.isEmpty {
                    unresolved += 1
                } else if let fragment, !candidates.contains(where: { hasFragment($0, fragment) }) {
                    unresolvedFragment += 1
                }
            }
        }
        #expect(total == result.linkCount)
        #expect(unresolved == result.unresolvedLinkCount)
        #expect(unresolvedFragment == result.unresolvedFragmentCount)
        #expect(result.unresolvedFragmentCount > 0)
    }
}
