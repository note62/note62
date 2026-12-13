import Foundation

/// The differences between MarkdownKit and a reference that are known and left as they are (issue #172): the file
/// `Fixtures/Conformance/known-differences.json` lists them by input, with the category and the counts that differ.
/// A difference that is not listed fails the test, and so does a listed one that is gone or has changed, so the list
/// is always true. Run the tests with `CONFORMANCE_WRITE=1` to write it again from the current results (the
/// categories of the entries that are listed already are kept, new ones are sorted by `categorize`; read the new
/// ones and fix their category by hand).
struct KnownDifferences: Codable {
    struct Category: Codable {
        /// `bug`: MarkdownKit differs from the reference and should be fixed; `intentional`: the difference is
        /// wanted (Obsidian syntax and so on) and written down in docs/02-format.md; `limitation`: MarkdownKit
        /// cannot do it yet and the cause is written down in docs/02-format.md.
        var kind: String
        var description: String
    }

    struct Entry: Codable, Equatable {
        var category: String
        /// The keys of the signature that differ, `key reference/MarkdownKit`.
        var difference: String
    }

    var categories: [String: Category]
    /// By suite (`commonmark`, `gfm`, `markdown-it`), then by input.
    var entries: [String: [String: Entry]]

    static let fileName = "known-differences.json"
    static let isWriting = ProcessInfo.processInfo.environment["CONFORMANCE_WRITE"] == "1"

    static func load() throws -> KnownDifferences {
        try JSONDecoder().decode(KnownDifferences.self, from: ConformanceFixtures.load(fileName))
    }

    private static let lock = NSLock()

    /// Checks an outcome against the file (or writes the file with `CONFORMANCE_WRITE=1`); one at a time, because
    /// the suites share the file.
    static func verify(_ outcome: ConformanceOutcome) throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var known = try load()
        let problems = outcome.check(against: &known)
        if isWriting { try known.write() }
        return problems
    }

    func write() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self) + Data("\n".utf8)
        try data.write(to: ConformanceFixtures.directory.appendingPathComponent(Self.fileName))
    }

    /// A first guess of the category of a difference, for the entries that are new in a written file.
    static func categorize(markdown: String, section: String, keys: [String]) -> String {
        let names = Set(keys.map { String($0.split(separator: " ")[0]) })
        if section.contains("Setext") || (!names.isDisjoint(with: ["h1", "h2"]) && names.contains("hr")) {
            return "setext"
        }
        if section.contains("HTML") { return "rawHTML" }
        if section.contains("reference definitions") || markdown.contains("]:") || markdown.contains("][") {
            return "referenceLinks"
        }
        if section.contains("Autolinks") { return "autolinks" }
        if !names.isDisjoint(with: ["link", "image"]) { return "inlineLinks" }
        if !names.isDisjoint(with: ["em", "strong", "del"]) { return "emphasis" }
        if names.contains("codeSpan") { return "codeSpans" }
        if !names.isDisjoint(with: ["item", "quote", "codeBlock"]) { return "containers" }
        return "other"
    }
}

/// What one suite found: the differences by input, to be checked against ``KnownDifferences``.
struct ConformanceOutcome {
    var suite: String
    /// The number of inputs and how many agree, by section.
    var sections: [String: (agree: Int, total: Int)] = [:]
    /// Differences by input: the keys that differ, and what is needed to categorize them.
    var found: [String: Difference] = [:]

    struct Difference {
        var keys: [String]
        var markdown: String
        var section: String
    }

    mutating func record(input: String, section: String, markdown: String, keys: [String]) {
        var entry = sections[section] ?? (0, 0)
        entry.total += 1
        if keys.isEmpty {
            entry.agree += 1
        } else {
            found[input] = Difference(keys: keys, markdown: markdown, section: section)
        }
        sections[section] = entry
    }

    var summary: String {
        let agree = sections.values.reduce(0) { $0 + $1.agree }
        let total = sections.values.reduce(0) { $0 + $1.total }
        var lines = ["CONFORMANCE \(suite): \(agree)/\(total)"]
        for (section, entry) in sections.sorted(by: { $0.key < $1.key }) {
            lines.append("CONFORMANCE   \(section): \(entry.agree)/\(entry.total)")
        }
        return lines.joined(separator: "\n")
    }

    /// The problems with the list of known differences (empty when it is true). With `CONFORMANCE_WRITE=1` the
    /// list is rewritten and no problem is reported.
    func check(against known: inout KnownDifferences) -> [String] {
        let listed = known.entries[suite] ?? [:]
        var written: [String: KnownDifferences.Entry] = [:]
        var problems: [String] = []
        for (input, difference) in found {
            let text = difference.keys.joined(separator: ", ")
            let category =
                listed[input]?.category
                ?? KnownDifferences.categorize(
                    markdown: difference.markdown, section: difference.section, keys: difference.keys)
            written[input] = KnownDifferences.Entry(category: category, difference: text)
            guard let entry = listed[input] else {
                problems.append("new difference \(input) (\(difference.section)): \(text)")
                continue
            }
            if entry.difference != text {
                problems.append("\(input) differs now in another way: \(text) (listed: \(entry.difference))")
            }
        }
        for input in listed.keys where found[input] == nil {
            problems.append("\(input) agrees now: remove it from \(KnownDifferences.fileName)")
        }
        if KnownDifferences.isWriting {
            known.entries[suite] = written
            return []
        }
        return problems.sorted()
    }
}
