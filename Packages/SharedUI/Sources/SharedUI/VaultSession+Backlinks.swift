import Foundation
import IndexKit
import VaultKit

// The panel of backlinks (docs/09): the notes that link to the open note. They come from the index, so a locked
// note (not indexed, docs/16) is not among them.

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

public struct BacklinksResult: Sendable, Equatable {
    public var linked: [BacklinkGroup] = []

    public init(linked: [BacklinkGroup] = []) {
        self.linked = linked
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

    /// The backlinks of the note at `path`. Empty until the index is ready.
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
        return BacklinksResult(linked: groups)
    }

    /// The lines of a text, split at LF only (like the editor counts them), without the CR of CRLF.
    nonisolated static func lines(of text: String) -> [String] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { bytes in
            String(bytes: bytes.last == 13 ? bytes.dropLast() : bytes[...], encoding: .utf8) ?? ""
        }
    }

    nonisolated static func snippet(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 160 ? String(trimmed.prefix(160)) + "…" : trimmed
    }
}
