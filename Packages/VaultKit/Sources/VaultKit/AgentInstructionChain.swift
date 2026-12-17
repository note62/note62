import Foundation

/// The `AGENTS.md` files that apply to a folder of a vault (docs/08, "Pravidla vaultu pro agenty"): the one in the
/// root and one in each folder down to the folder, like Codex reads them. The nearer one is later in the chain and
/// wins where it disagrees. Which files may be passed on (locked, excluded, links) is the caller's decision.
public enum AgentInstructionChain {
    public static let fileName = "AGENTS.md"
    /// A file over this size is not read at all.
    public static let maxBytes = 256 * 1_024

    /// One file of the chain.
    public struct Entry: Sendable, Equatable {
        /// The vault path of the file.
        public var path: String
        /// The text without a byte order mark.
        public var text: String

        public init(path: String, text: String) {
            self.path = path
            self.text = text
        }
    }

    /// The files of a chain as one text.
    public struct Combined: Sendable, Equatable {
        public var text: String
        /// True when the farthest files were cut to fit the limit.
        public var truncated: Bool
        /// The number of characters of the whole chain.
        public var totalCharacters: Int
    }

    /// The folder `path` belongs to: a note (`.md`) lies in its parent, anything else is taken for a folder. A path
    /// that `isDirectory` confirms is a folder even when its name ends in `.md`.
    public static func folder(forPath path: String, isDirectory: (String) -> Bool = { _ in false }) -> String {
        let components = VaultPath.components(path)
        guard let last = components.last else { return "" }
        let isNote = last.lowercased().hasSuffix(".md") && !isDirectory(components.joined(separator: "/"))
        return (isNote ? components.dropLast() : components[...]).joined(separator: "/")
    }

    /// The paths of the files that may exist for `folder`, from the root to the folder.
    public static func candidates(forFolder folder: String) -> [String] {
        var paths = [fileName]
        var parent = ""
        for component in VaultPath.components(folder) {
            parent = VaultPath.join(parent, component)
            paths.append(VaultPath.join(parent, fileName))
        }
        return paths
    }

    /// The files of the chain for `folder` that exist, are plain text and that `canReveal` lets through, root
    /// first. An empty file, one that holds a lock header and one that cannot be read are left out.
    public static func load(vault: Vault, folder: String, canReveal: (String) -> Bool) -> [Entry] {
        candidates(forFolder: folder).compactMap { path in
            guard canReveal(path), let text = try? vault.readNote(at: path, maxBytes: maxBytes) else { return nil }
            let clean = String(text.drop { $0 == "\u{FEFF}" })
            guard !clean.hasPrefix("N62LOCK "), !clean.allSatisfy(\.isWhitespace) else { return nil }
            return Entry(path: path, text: clean)
        }
    }

    /// The chain as one text of at most `limit` characters. Each file is headed with its path; when the text does
    /// not fit, the nearest files are kept whole and the farthest are cut (the nearest win anyway). `truncated`
    /// is true when something was cut; `totalCharacters` counts the whole chain.
    public static func combined(_ entries: [Entry], limit: Int) -> Combined {
        let blocks = entries.map { entry -> String in
            entries.count == 1 && entry.path == fileName ? entry.text : "## \(entry.path)\n\n\(entry.text)"
        }
        let total = blocks.reduce(0) { $0 + $1.count } + max(0, blocks.count - 1) * 2
        guard total > limit else {
            return Combined(text: blocks.joined(separator: "\n\n"), truncated: false, totalCharacters: total)
        }
        var kept: [String] = []
        var remaining = limit
        for block in blocks.reversed() {
            let size = block.count + (kept.isEmpty ? 0 : 2)
            if size <= remaining {
                kept.append(block)
                remaining -= size
            } else {
                if remaining > 0 && kept.isEmpty { kept.append(String(block.prefix(remaining))) }
                break
            }
        }
        return Combined(text: kept.reversed().joined(separator: "\n\n"), truncated: true, totalCharacters: total)
    }
}
