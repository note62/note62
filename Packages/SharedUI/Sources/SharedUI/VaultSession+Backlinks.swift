import Foundation
import IndexKit
import MarkdownKit
import VaultKit

// The panel of backlinks (docs/09): the notes that link to the open note, and the notes that only mention its
// name. Both come from the index, so a locked note (not indexed, docs/16) is in neither.

/// One place of a note that links to the open note.
public struct BacklinkMention: Identifiable, Hashable, Sendable {
    public var id: String { "\(line)|\(text)" }
    /// 0-based line of the link.
    public let line: Int
    /// The line with the link, trimmed.
    public let text: String
}

/// A note that links to the open note, with the places.
public struct BacklinkGroup: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let title: String
    public let mentions: [BacklinkMention]
}

/// A note that contains the name of the open note (or an alias) as plain text.
public struct UnlinkedMention: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let title: String
    public let line: Int
    /// The line with the mention, trimmed.
    public let text: String
    /// What was found (as written in the note), and where in the text of the note (UTF-16).
    public let term: String
    public let range: NSRange
}

public struct BacklinksResult: Sendable, Equatable {
    public var linked: [BacklinkGroup] = []
    public var unlinked: [UnlinkedMention] = []

    public init(linked: [BacklinkGroup] = [], unlinked: [UnlinkedMention] = []) {
        self.linked = linked
        self.unlinked = unlinked
    }
}

extension VaultSession {
    /// How many other notes link to the note at `path` (the number the status bar shows): one query of the index,
    /// no reading of notes. Zero until the index is ready and for a locked note.
    public func backlinkCount(for path: String) async -> Int {
        guard let index, !isLockedPath(path), let note = try? await index.note(atPath: path) else { return 0 }
        let found = (try? await index.backlinks(to: note.id)) ?? []
        let own = VaultPath.normalized(path)
        return Set(found.map { VaultPath.normalized($0.source.path) }).subtracting([own]).count
    }

    /// The backlinks and the unlinked mentions of the note at `path`. Empty until the index is ready.
    public func backlinks(for path: String) async -> BacklinksResult {
        guard let index, !isLockedPath(path), let note = try? await index.note(atPath: path) else {
            return BacklinksResult()
        }
        let vault = vault
        let found = (try? await index.backlinks(to: note.id)) ?? []
        var building: [String] = []
        var buildingByPath: [String: (title: String, lines: [Int])] = [:]
        for item in found where VaultPath.normalized(item.source.path) != VaultPath.normalized(path) {
            if buildingByPath[item.source.path] == nil {
                building.append(item.source.path)
                buildingByPath[item.source.path] = (item.source.title, [])
            }
            buildingByPath[item.source.path]?.lines.append(item.link.line)
        }
        let (order, byPath) = (building, buildingByPath)
        let groups = await OffMain.job { () -> [BacklinkGroup] in
            order.compactMap { source -> BacklinkGroup? in
                guard let entry = byPath[source], let text = try? vault.readNote(at: source) else { return nil }
                let lines = Self.lines(of: text)
                let mentions = Set(entry.lines).sorted().compactMap { line -> BacklinkMention? in
                    guard lines.indices.contains(line) else { return nil }
                    return BacklinkMention(line: line, text: Self.snippet(lines[line]))
                }
                return BacklinkGroup(path: source, title: entry.title, mentions: mentions)
            }
        }.value

        var terms = [note.title]
        let stem = LockedNoteName.stem(VaultPath.name(of: path))
        if FuzzyMatcher.fold(stem) != FuzzyMatcher.fold(note.title) { terms.append(stem) }
        terms += Self.aliases(inFrontmatter: note.frontmatterJSON)
        // A note that links here is also listed as a mention when some mention stays outside the links.
        let unlinked = await unlinkedMentions(of: terms, excluding: [VaultPath.normalized(path)])
        return BacklinksResult(linked: groups, unlinked: unlinked)
    }

    /// The lines of a text, split at LF only (like the editor counts them), without the CR of CRLF.
    nonisolated static func lines(of text: String) -> [String] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { bytes in
            String(bytes: bytes.last == 13 ? bytes.dropLast() : bytes[...], encoding: .utf8) ?? ""
        }
    }

    private func unlinkedMentions(of terms: [String], excluding: Set<String>) async -> [UnlinkedMention] {
        guard let index else { return [] }
        let vault = vault
        var candidates: [(path: String, title: String)] = []
        var seen = excluding
        for term in terms where term.count >= 3 {
            let phrase = "\"" + term.replacingOccurrences(of: "\"", with: " ") + "\""
            let hits = (try? await index.search(phrase, limit: 100, prefixLast: false)) ?? []
            for hit in hits where seen.insert(VaultPath.normalized(hit.note.path)).inserted {
                candidates.append((hit.note.path, hit.note.title))
            }
        }
        let sorted = candidates.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return await OffMain.job { () -> [UnlinkedMention] in
            sorted.compactMap { candidate -> UnlinkedMention? in
                guard let text = try? vault.readNote(at: candidate.path) else { return nil }
                return Self.firstMention(of: terms, in: text, path: candidate.path, title: candidate.title)
            }
        }.value
    }

    /// The first place in `text` where one of `terms` stands as a word outside links, code, comments and the
    /// frontmatter.
    nonisolated static func firstMention(
        of terms: [String], in text: String, path: String, title: String
    ) -> UnlinkedMention? {
        let document = MarkdownDocument(text)
        var skipped: [NSRange] = document.links.map(\.location.nsRange)
        skipped += document.codeBlocks.map(\.location.nsRange)
        skipped += document.comments.map(\.location.nsRange)
        skipped += document.tokens.filter { $0.kind == .inlineCode }.map(\.nsRange)
        if let frontmatter = document.frontmatter { skipped.append(frontmatter.location.nsRange) }
        let string = text as NSString
        var best: (range: NSRange, term: String)?
        for term in terms where !term.isEmpty {
            var from = 0
            while from < string.length {
                let range = string.range(
                    of: term, options: [.caseInsensitive, .diacriticInsensitive],
                    range: NSRange(location: from, length: string.length - from))
                guard range.location != NSNotFound else { break }
                from = NSMaxRange(range)
                guard isWord(range, in: string),
                    !skipped.contains(where: { NSIntersectionRange($0, range).length > 0 })
                else { continue }
                if best == nil || range.location < best!.range.location {
                    best = (range, string.substring(with: range))
                }
                break
            }
        }
        guard let best else { return nil }
        let line = document.line(at: best.range.location)
        return UnlinkedMention(
            path: path, title: title, line: line, text: snippet(document.lineText(line)), term: best.term,
            range: best.range)
    }

    private nonisolated static func isWord(_ range: NSRange, in text: NSString) -> Bool {
        func isLetter(_ unit: unichar) -> Bool {
            guard let scalar = Unicode.Scalar(unit) else { return false }
            return CharacterSet.alphanumerics.contains(scalar)
        }
        if range.location > 0, isLetter(text.character(at: range.location - 1)) { return false }
        if NSMaxRange(range) < text.length, isLetter(text.character(at: NSMaxRange(range))) { return false }
        return true
    }

    nonisolated static func snippet(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 160 ? String(trimmed.prefix(160)) + "…" : trimmed
    }

    // MARK: - Link a mention

    /// Turns the mention into a link: the text becomes `[[Name]]` (or `[[Name|text]]` when the text is not the
    /// name). The note is rewritten byte for byte except for that place. `false` when the note changed since.
    @discardableResult
    public func link(_ mention: UnlinkedMention, to path: String) async -> Bool {
        let vault = vault
        let name = LockedNoteName.stem(VaultPath.name(of: path))
        let source = mention.path
        guard !isLockedPath(source) else { return false }
        // The note may be open: its unsaved text goes to disk first, and it is read again afterwards.
        if let open = openNote, VaultPath.normalized(open.path) == VaultPath.normalized(source) {
            open.flushNow()
            // The save found the file changed by somebody else: the editor asks the user first.
            if open.conflict != nil { return false }
        }
        let done = await OffMain.job { () -> Bool in
            guard let text = try? vault.readNote(at: source) else { return false }
            let string = text as NSString
            guard NSMaxRange(mention.range) <= string.length, string.substring(with: mention.range) == mention.term
            else { return false }
            let link =
                FuzzyMatcher.fold(mention.term) == FuzzyMatcher.fold(name) && mention.term == name
                ? "[[\(name)]]" : "[[\(name)|\(mention.term)]]"
            let updated = string.replacingCharacters(in: mention.range, with: link)
            // A BOM is not part of the text that `readNote` returns, but it is kept in the file.
            let bytes = (try? vault.url(for: source)).flatMap { try? Data(contentsOf: $0) }
            let bom = bytes?.starts(with: [0xEF, 0xBB, 0xBF]) == true
            // Only while the note is still the text the mention was found in.
            return (try? vault.replaceNote((bom ? "\u{FEFF}" : "") + updated, at: source, ifUnchangedFrom: text)) != nil
        }.value
        if done {
            await handle([.changed(source)])
            indexRevision += 1
        }
        return done
    }
}
