import Foundation

/// The task token grammar, read from `task-grammar.json` (the same file the JS renderer uses, copied
/// into the app bundle from Web/src). One definition of the token boundaries for both sides; the
/// `cases` in the file run in the Swift selftest and in the vitest suite.
struct TaskGrammar {
    struct Case {
        let token: String
        let text: String
        let expected: [String]
    }

    private let tokens: [String: (pattern: String, flags: String)]
    let cases: [Case]

    static let shared: TaskGrammar = {
        guard let url = Bundle.main.url(forResource: "task-grammar", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["tokens"] as? [String: [String: String]]
        else { fatalError("task-grammar.json missing from the app bundle") }
        var tokens: [String: (String, String)] = [:]
        for (name, t) in raw { tokens[name] = (t["pattern"] ?? "", t["flags"] ?? "") }
        let cases = (root["cases"] as? [[Any]] ?? []).compactMap { c -> Case? in
            guard c.count == 3, let t = c[0] as? String, let s = c[1] as? String, let e = c[2] as? [String] else { return nil }
            return Case(token: t, text: s, expected: e)
        }
        return TaskGrammar(tokens: tokens, cases: cases)
    }()

    private init(tokens: [String: (pattern: String, flags: String)], cases: [Case]) {
        self.tokens = tokens
        self.cases = cases
    }

    /// Compiled regular expression of a token; `prefix` is put before the pattern (e.g. "^").
    func regex(_ name: String, prefix: String = "") -> NSRegularExpression {
        guard let t = tokens[name] else { fatalError("unknown token \(name)") }
        let options: NSRegularExpression.Options = t.flags.contains("i") ? [.caseInsensitive] : []
        return try! NSRegularExpression(pattern: prefix + t.pattern, options: options)
    }
}
