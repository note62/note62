import Foundation
import LockKit
import VaultKit

/// Where a `[[link]]` points.
public struct NoteLinkTarget: Hashable, Sendable {
    /// Vault-relative path of the note.
    public let path: String
    /// Several notes matched at the same distance.
    public let isAmbiguous: Bool

    public init(path: String, isAmbiguous: Bool = false) {
        self.path = path
        self.isAmbiguous = isAmbiguous
    }
}

/// Resolves link targets against the notes of the tree (docs/02: exact path, then unique file name, with
/// several matches the nearest note by folder distance; case and Unicode normalization are ignored, an exact
/// match of the case wins). Aliases need the index and are not covered yet.
public struct NoteLinkIndex: Sendable {
    private struct Entry: Sendable {
        let path: String
        let folders: [String]
    }

    /// Note paths by file name without extension (folded).
    private var byName: [String: [Entry]] = [:]
    /// Note paths by the whole path without extension (folded). Notes whose paths differ in case only (possible on
    /// a case-sensitive volume) are all kept.
    private var byPath: [String: [Entry]] = [:]
    /// Attachments (images, PDFs, ...) by file name with the extension (folded). A protected attachment
    /// (`photo.jpg.n62lock`, docs/16) is found under the name of the plain file, which is what a link says.
    private var attachmentsByName: [String: [Entry]] = [:]
    /// The same by the whole path (folded), the path of a protected attachment without `.n62lock`.
    private var attachmentsByPath: [String: [Entry]] = [:]
    /// Every item of the tree by its path (NFC), the first one when two paths are the same: `TreeItem.item(at:)`
    /// without walking the tree, for the code that looks up many paths.
    private var itemsByPath: [String: TreeItem] = [:]
    /// What the preview draws for a wikilink with a path, built once: the file by the path it is shown under (the
    /// plain path of a protected one), as written and in lower case. Of several files the first by stored path.
    private var previewByShown: [String: Entry] = [:]
    private var previewByShownLower: [String: Entry] = [:]
    /// How many attachments the index of the preview paths holds (tests: it is built once, not for every link).
    var previewIndexCount: Int { previewByShown.count }

    public init(root: TreeItem) {
        func visit(_ item: TreeItem) {
            let key = VaultPath.normalized(item.id)
            if itemsByPath[key] == nil { itemsByPath[key] = item }
            if item.kind == .note {
                let stem = LockedNoteName.stem(item.id)
                let entry = Entry(path: item.id, folders: Array(VaultPath.components(item.id).dropLast()))
                byName[Self.fold(LockedNoteName.stem(item.name)), default: []].append(entry)
                byPath[Self.fold(stem), default: []].append(entry)
            }
            if item.kind == .attachment {
                let entry = Entry(path: item.id, folders: Array(VaultPath.components(item.id).dropLast()))
                let plainName = LockedAttachment.plainName(of: item.name) ?? item.name
                attachmentsByName[Self.fold(plainName), default: []].append(entry)
                attachmentsByPath[Self.fold(LockedAttachment.plainPath(of: item.id) ?? item.id), default: []]
                    .append(entry)
            }
            item.children.forEach(visit)
        }
        visit(root)
        // Sorted once, so that every lookup of a path is a dictionary access.
        for entry in attachmentsByName.values.joined().sorted(by: { $0.path < $1.path }) {
            let shown = LockedAttachment.plainPath(of: entry.path) ?? entry.path
            if previewByShown[shown] == nil { previewByShown[shown] = entry }
            if previewByShownLower[shown.lowercased()] == nil { previewByShownLower[shown.lowercased()] = entry }
        }
    }

    /// The item at a vault path (as `TreeItem.item(at:)`, but one lookup).
    public func item(at path: String) -> TreeItem? {
        itemsByPath[VaultPath.normalized(VaultPath.components(path).joined(separator: "/"))]
    }

    private static func fold(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The note a target written in `note` points to; `nil` when nothing matches.
    public func resolve(_ target: String, from note: String) -> NoteLinkTarget? {
        var name = target.trimmingCharacters(in: .whitespaces)
        while name.hasPrefix("/") { name.removeFirst() }
        if name.lowercased().hasSuffix(".md") { name = String(name.dropLast(3)) }
        guard !name.isEmpty else { return nil }
        let key = Self.fold(name)
        let written = name.precomposedStringWithCanonicalMapping
        if let samePath = byPath[key] {
            if samePath.count == 1 { return NoteLinkTarget(path: samePath[0].path) }
            // Paths that differ in case only: the exact spelling wins.
            let exact = samePath.filter { Self.stem($0.path) == written }
            if exact.count == 1 { return NoteLinkTarget(path: exact[0].path) }
            return NoteLinkTarget(path: (exact.first ?? samePath[0]).path, isAmbiguous: true)
        }
        guard let candidates = byName[Self.fold((name as NSString).lastPathComponent)] else { return nil }
        // `Folder/Name`: only notes whose path ends with it.
        let suffix = "/" + key
        var pool =
            name.contains("/")
            ? candidates.filter { Self.fold(LockedNoteName.stem($0.path)).hasSuffix(suffix) }
            : candidates
        guard !pool.isEmpty else { return nil }
        // An exact match of the case wins over the others, before the distance counts (like `LinkResolver`).
        let exact = pool.filter {
            let stem = Self.stem($0.path)
            return stem == written || stem.hasSuffix("/" + written)
        }
        if !exact.isEmpty { pool = exact }
        if pool.count == 1 { return NoteLinkTarget(path: pool[0].path) }
        let from = Array(VaultPath.components(note).dropLast())
        let ranked = pool.map { ($0, Self.distance(from, $0.folders)) }.sorted { $0.1 < $1.1 }
        let best = ranked[0]
        let tie = ranked[1].1 == best.1
        return NoteLinkTarget(path: best.0.path, isAmbiguous: tie)
    }

    private static func stem(_ path: String) -> String {
        LockedNoteName.stem(path).precomposedStringWithCanonicalMapping
    }

    /// Steps up from `from` to the common ancestor plus steps down to `to`.
    static func distance(_ from: [String], _ to: [String]) -> Int {
        var common = 0
        while common < from.count, common < to.count, from[common] == to[common] { common += 1 }
        return (from.count - common) + (to.count - common)
    }

    /// The attachment a target such as `Ararat-2026-12-10-1530.jpg` or `attachments/a.pdf` points to: by name
    /// (the nearest one when several files have it), by the exact path from the root of the vault (also written
    /// with a leading `/`), or by a path that ends with the target. The exact path wins over the ends.
    /// `keepingSpaces`: a decoded Markdown path, whose spaces at the ends belong to the name (`%20photo.png`).
    public func resolveAttachment(_ target: String, from note: String, keepingSpaces: Bool = false) -> NoteLinkTarget? {
        var name = keepingSpaces ? target : target.trimmingCharacters(in: .whitespaces)
        while name.hasPrefix("/") { name.removeFirst() }
        guard !name.isEmpty, let candidates = attachmentsByName[Self.fold((name as NSString).lastPathComponent)]
        else { return nil }
        var matching = candidates
        if name.contains("/") {
            // By the path the link shows: a protected attachment (`.n62lock`) is found under its plain name.
            let key = Self.fold(name)
            func shown(_ entry: Entry) -> String { Self.fold(Self.shownPath(entry)) }
            let exact = candidates.filter { shown($0) == key }
            let exactCase = exact.filter { Self.shownPath($0) == name }
            matching =
                !exactCase.isEmpty
                ? exactCase : exact.isEmpty ? candidates.filter { shown($0).hasSuffix("/" + key) } : exact
        }
        let from = Array(VaultPath.components(note).dropLast())
        let ranked = matching.sorted { Self.distance(from, $0.folders) < Self.distance(from, $1.folders) }
        return ranked.first.map { NoteLinkTarget(path: $0.path) }
    }

    /// The path a link shows for an attachment: a protected one (`.n62lock`) under its plain name.
    private static func shownPath(_ entry: Entry) -> String {
        LockedAttachment.plainPath(of: entry.path) ?? entry.path
    }

    /// The attachment a link of `note` points to, written as a path relative to the note (`attachments/a.png`,
    /// `../a.png`), as a path from the root of the vault, or as a bare name. The result is the file as it is stored
    /// (a protected attachment has the `.n62lock` suffix).
    /// `keepingSpaces` as in `resolveAttachment(_:from:keepingSpaces:)`.
    public func resolveAttachment(
        linkTarget target: String, from note: String, keepingSpaces: Bool = false
    ) -> NoteLinkTarget? {
        let written = keepingSpaces ? target : target.trimmingCharacters(in: .whitespaces)
        guard !written.isEmpty else { return nil }
        // A bare name is a path beside the note first (the renderer asks for exactly that file), then a name.
        let candidates =
            written.contains("/")
            ? [VaultSession.relativePath(written, from: note), VaultSession.relativePath("/" + written, from: note)]
            : [VaultSession.relativePath(written, from: note)]
        for candidate in candidates.compactMap({ $0 }) {
            // A case-sensitive vault can hold `A.png` and `a.png`: the exact path wins, as the preview serves it.
            let bucket = attachmentsByPath[Self.fold(candidate)] ?? []
            if let found = bucket.first(where: { Self.shownPath($0) == candidate }) ?? bucket.first {
                return NoteLinkTarget(path: found.path)
            }
        }
        return resolveAttachment(written, from: note, keepingSpaces: keepingSpaces)
    }

    /// The attachment a link of `note` shows, as the file is stored. A wikilink (`![[...]]`) is resolved as the
    /// preview does (`targets(from:)`: a bare name by the nearest file, a path as a path from the root of the
    /// vault), the other links as Markdown does. Protecting a note and drawing it must pick the same file.
    public func resolveAttachment(linkTarget target: String, isWikilink: Bool, from note: String) -> NoteLinkTarget? {
        if isWikilink, let shown = previewAttachment(target, from: note) { return shown }
        // A Markdown destination is decoded already: its spaces are part of the name, as the preview reads it.
        return resolveAttachment(linkTarget: target, from: note, keepingSpaces: !isWikilink)
    }

    /// The file the preview draws for the wikilink text `written`: the single mapping behind `targets(from:)`.
    func previewAttachment(_ written: String, from note: String) -> NoteLinkTarget? {
        let key = written.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        guard key.contains("/") else { return resolveAttachment(key, from: note) }
        let found = previewByShown[key] ?? previewByShownLower[key.lowercased()]
        return found.map { NoteLinkTarget(path: $0.path) }
    }

    /// Every target a note could be written as, resolved from `note`: file names and paths, as written and in
    /// lower case. This is what the preview needs up front (it never searches the vault itself).
    public func targets(from note: String) -> [String: NoteLinkTarget] {
        var result: [String: NoteLinkTarget] = [:]
        for (_, entries) in byName {
            for entry in entries {
                let stem = LockedNoteName.stem(entry.path)
                let name = (stem as NSString).lastPathComponent
                for key in [name, name.lowercased()] where result[key] == nil {
                    result[key] = resolve(key, from: note)
                }
                for key in [stem, stem.lowercased()] where result[key] == nil {
                    result[key] = resolve(key, from: note) ?? NoteLinkTarget(path: entry.path)
                }
            }
        }
        for (_, entries) in attachmentsByName {
            for entry in entries {
                // The page shows a protected attachment under the name of the plain file (`photo.jpg`): its URL is
                // served from the `.n62lock` file next to it (docs/16), so the page never sees the suffix.
                let shown = LockedAttachment.plainPath(of: entry.path) ?? entry.path
                let name = (shown as NSString).lastPathComponent
                for key in [name, name.lowercased(), shown, shown.lowercased()] where result[key] == nil {
                    result[key] = previewAttachment(key, from: note).map {
                        NoteLinkTarget(path: LockedAttachment.plainPath(of: $0.path) ?? $0.path)
                    }
                }
            }
        }
        return result
    }
}
