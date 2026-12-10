import Foundation

/// Minimal link resolver for the prototype (the real one lives in IndexKit). It implements the
/// rules of docs/02: exact path, unique file name, alias; ties go to the nearest folder, equal
/// distance is ambiguous. The preview JS never searches the vault, it only receives the result.
struct VaultIndex {
    let root: URL
    let files: [String]
    let notes: [String]
    private let aliases: [String: [String]]

    init(root: URL) {
        self.root = root
        var all: [String] = []
        let base = root.resolvingSymlinksInPath().path
        if let e = FileManager.default.enumerator(at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in e {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                var rel = String(url.resolvingSymlinksInPath().path.dropFirst(base.count))
                if rel.hasPrefix("/") { rel.removeFirst() }
                all.append(rel.precomposedStringWithCanonicalMapping)
            }
        }
        files = all.sorted()
        notes = files.filter { $0.lowercased().hasSuffix(".md") }
        var al: [String: [String]] = [:]
        for n in notes {
            guard let text = try? String(contentsOf: root.appendingPathComponent(n), encoding: .utf8) else { continue }
            for a in VaultIndex.aliases(in: text) { al[a.precomposedStringWithCanonicalMapping.lowercased(), default: []].append(n) }
        }
        aliases = al
    }

    private static func aliases(in text: String) -> [String] {
        guard text.hasPrefix("---\n"), let end = text.range(of: "\n---", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) else { return [] }
        let fm = String(text[text.startIndex..<end.lowerBound])
        guard let m = fm.range(of: #"(?m)^aliases:\s*\[(.*)\]"#, options: .regularExpression) else { return [] }
        let inner = fm[m].drop(while: { $0 != "[" }).dropFirst().dropLast()
        return inner.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }.filter { !$0.isEmpty }
    }

    func text(of path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func stripMd(_ s: String) -> String { s.lowercased().hasSuffix(".md") ? String(s.dropLast(3)) : s }

    /// Folder distance in the tree (steps up from the source folder plus steps down to the target's):
    /// same folder is 0, a subfolder or the parent is 1. Smaller is nearer; equal distance is ambiguous.
    private func distance(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: "/").dropLast(), y = b.split(separator: "/").dropLast()
        let common = zip(x, y).prefix(while: { $0 == $1 }).count
        return (x.count - common) + (y.count - common)
    }

    func resolve(from: String, target raw: String) -> (path: String, ambiguous: Bool)? {
        let t = stripMd(raw.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces))
        guard !t.isEmpty else { return nil }
        let lower = t.lowercased()
        let exact = files.filter { stripMd($0) == t || $0 == t }
        if exact.count == 1 { return (exact[0], false) }
        var c = files.filter {
            let base = String($0.split(separator: "/").last ?? "")
            return stripMd(base).lowercased() == lower || base.lowercased() == lower || (t.contains("/") && stripMd($0).lowercased() == lower)
        }
        if c.isEmpty { c = aliases[lower] ?? [] }
        if c.isEmpty { return nil }
        if c.count == 1 { return (c[0], false) }
        let scored = c.map { (distance(from, $0), $0) }.sorted { $0.0 < $1.0 }
        return (scored[0].1, scored[0].0 == scored[1].0)
    }

    private static let linkRegex = try! NSRegularExpression(pattern: #"!?\[\[([^\]\n]*)\]\]"#)

    private func targets(in text: String) -> [(target: String, isEmbed: Bool)] {
        let ns = text as NSString
        return Self.linkRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            let whole = ns.substring(with: m.range)
            var head = ns.substring(with: m.range(at: 1))
            if let r = head.range(of: #"\\?\|"#, options: .regularExpression) { head = String(head[head.startIndex..<r.lowerBound]) }
            if let h = head.firstIndex(of: "#") { head = String(head[head.startIndex..<h]) }
            return (head.trimmingCharacters(in: .whitespaces), whole.hasPrefix("!"))
        }
    }

    /// Everything the preview needs for a note: `links` (target -> path) of the note itself, `notes`
    /// (text of the transcluded notes) and `noteLinks` (the same kind of map for every transcluded
    /// note, because a target resolves relative to the note it is written in).
    func environment(for notePath: String, text: String) -> (links: [String: Any], noteLinks: [String: [String: Any]], notes: [String: String]) {
        var notes: [String: String] = [:]
        var noteLinks: [String: [String: Any]] = [:]
        // shallowest depth at which a note was processed: a note first reached beyond the depth limit
        // (where nothing is collected) must be processed again when a shorter path reaches it
        var processedDepth: [String: Int] = [:]
        func collect(_ from: String, _ body: String, _ depth: Int) -> [String: Any] {
            var links: [String: Any] = [:]
            if depth > 3 { return links }
            for (target, isEmbed) in targets(in: body) {
                if !isEmbed, links[target] != nil { continue } // same target again: nothing new to resolve
                guard !target.isEmpty, let r = resolve(from: from, target: target) else { continue }
                if links[target] == nil { links[target] = r.ambiguous ? ["path": r.path, "ambiguous": true] : r.path }
                let child = depth + 1
                if isEmbed, r.path.lowercased().hasSuffix(".md"), (processedDepth[r.path] ?? Int.max) > child, let t = self.text(of: r.path) {
                    processedDepth[r.path] = child // set first: a cycle never comes back at a smaller depth
                    notes[r.path] = t
                    noteLinks[r.path] = collect(r.path, t, child)
                }
            }
            return links
        }
        let links = collect(notePath, text, 0)
        return (links, noteLinks, notes)
    }
}
