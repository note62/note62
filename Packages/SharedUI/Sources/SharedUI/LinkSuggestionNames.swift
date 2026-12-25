import EditorKit
import IndexKit
import LockKit
import Synchronization
import VaultKit

/// What `[[` and `![[` suggest from, for one state of the tree and the index (#1257). The names are folded and put
/// in order once, by the first list that needs them, which is computed off the main thread.
final class LinkSuggestionNames: Sendable {
    private let tree: TreeItem
    private let indexed: [IndexedNote]
    private let cache = Mutex<Prepared?>(nil)

    init(tree: TreeItem, indexed: [IndexedNote]) {
        self.tree = tree
        self.indexed = indexed
    }

    /// The list for a trimmed `query`; `create` is offered when no note has the name of the query.
    func suggestions(query: String, isEmbed: Bool, create: LinkSuggestion?, limit: Int) -> [LinkSuggestion] {
        let prepared = prepared
        var result = prepared.notes(query: query, limit: limit)
        if isEmbed { result = prepared.files(query: query) + result }
        if let create, prepared.stems[VaultPath.folded(query)] == nil { result.append(create) }
        return result
    }

    private var prepared: Prepared {
        cache.withLock { cached in
            if let cached { return cached }
            let built = Prepared(tree: tree, indexed: indexed)
            cached = built
            return built
        }
    }

    private struct File: Sendable {
        /// The name links use: a protected attachment (`pic.png.n62lock`) is linked by its plain name.
        let name: String
        let folded: [Character]
        let folder: String
        let plainPath: String
    }

    private struct Match {
        let order: Int
        let score: Double
        let alias: String?
    }

    private struct Prepared: Sendable {
        /// By title, the order of notes that match equally well.
        let candidates: [FoldedCandidate]
        /// How many notes have a name: one that two have is written with its folder.
        let stems: [String: Int]
        let attachments: [File]
        let fileNames: [String: Int]

        init(tree: TreeItem, indexed: [IndexedNote]) {
            let found = VaultSession.candidates(tree: tree, indexed: indexed)
            var stems: [String: Int] = [:]
            for candidate in found { stems[VaultPath.folded(Self.stem(candidate.path)), default: 0] += 1 }
            self.stems = stems
            candidates = found.sorted(by: QuickOpenCandidate.titleOrder).map(FoldedCandidate.init)
            var attachments: [File] = []
            func walk(_ item: TreeItem) {
                for child in item.children {
                    if child.isFolder {
                        walk(child)
                    } else if child.isAttachment {
                        let name = LockedAttachment.plainName(of: child.name) ?? child.name
                        attachments.append(
                            File(
                                name: name, folded: Array(FuzzyMatcher.fold(name)),
                                folder: VaultPath.parent(of: child.id),
                                plainPath: LockedAttachment.plainPath(of: child.id) ?? child.id))
                    }
                }
            }
            walk(tree)
            self.attachments = attachments
            var fileNames: [String: Int] = [:]
            for file in attachments { fileNames[VaultPath.folded(file.name), default: 0] += 1 }
            self.fileNames = fileNames
        }

        private static func stem(_ path: String) -> String {
            LockedNoteName.stem(VaultPath.name(of: path))
        }

        /// The notes as quick open ranks them, without recent notes.
        func notes(query: String, limit: Int) -> [LinkSuggestion] {
            let words = FuzzyMatcher.words(query).map(Array.init)
            let hits: [(FoldedCandidate, String?)]
            if words.isEmpty {
                hits = candidates.prefix(limit).map { ($0, nil) }
            } else {
                var matches: [Match] = []
                for (order, candidate) in candidates.enumerated() {
                    guard let match = candidate.bestScore(words) else { continue }
                    matches.append(Match(order: order, score: match.score, alias: match.alias))
                }
                matches.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
                hits = matches.prefix(limit).map { (candidates[$0.order], $0.alias) }
            }
            return hits.map { hit, alias in
                let path = hit.candidate.path
                let folder = VaultPath.parent(of: path)
                let stem = Self.stem(path)
                let isShared = stems[VaultPath.folded(stem), default: 0] > 1
                return LinkSuggestion(
                    kind: .note, title: hit.candidate.title,
                    detail: alias.map { "= \($0)" } ?? (folder.isEmpty ? nil : folder),
                    insertText: isShared ? VaultPath.join(folder, stem) : stem)
            }
        }

        /// Files of the vault (images, PDFs, ...) whose name matches, for `![[`.
        func files(query: String) -> [LinkSuggestion] {
            let words = FuzzyMatcher.words(query).map(Array.init)
            let ranked = attachments.compactMap { file -> (File, Double)? in
                FuzzyMatcher.score(words: words, inFolded: file.folded).map { (file, $0) }
            }.sorted { $0.1 > $1.1 }
            return ranked.prefix(10).map { file, _ in
                let isUnique = fileNames[VaultPath.folded(file.name), default: 0] == 1
                return LinkSuggestion(
                    kind: .attachment, title: file.name, detail: file.folder,
                    insertText: isUnique ? file.name : file.plainPath)
            }
        }
    }
}
