import Foundation
import VaultKit

// What the agent changed with its own tools, outside ACP (docs/08, "Zápis mimo Note62"). The files of the vault are
// remembered when a turn starts and compared when it ends, so every change can be shown as a diff and undone. What
// the agent writes is untrusted: nothing here follows a link, reads outside the vault or touches a path the agent
// may not see (`AgentNoteAccess`).

/// Why `ACPClient.revert(path:)` did nothing.
public enum ACPRevertError: Error, Equatable, Sendable {
    /// The path is not one of the notes the last turn changed, or its earlier text was not kept, or the agent may not
    /// see it.
    case notAvailable
    /// The note is not what the diff showed any more (the person edited it, the agent went on).
    case conflict
    case failed
}

/// A note the agent changed with its own tools during a turn.
public struct ACPFileChange: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case created
        case modified
        /// The note is gone.
        case deleted
        /// The note differs, but its earlier text was not kept (too large, or the memory limit was reached): there is no
        /// diff and nothing to undo.
        case changed
    }

    public var id: String { path }
    /// The vault-relative path.
    public let path: String
    public let kind: Kind
    /// The text before the turn (normalized); `nil` for a created note and for `changed`.
    public let before: String?
    /// The text after the turn (normalized); `nil` for a deleted note and for `changed`.
    public let after: String?

    /// What the turn did, line by line.
    public var diff: [DiffLine] { LineDiff.compute(old: before ?? "", new: after ?? "") }

    /// Whether `ACPClient.revert(path:)` can put the note back.
    public var isRevertible: Bool { kind != .changed }
}

/// The limits of the memory of the tracker. The notes beyond them are still compared (by size and a digest), only
/// their text is not kept.
struct ACPChangeLimits: Sendable {
    /// A note above this many bytes is not kept.
    var maxNoteBytes = 1_048_576
    /// The texts kept in all.
    var maxTotalBytes = 48 * 1_048_576
    /// The notes looked at; a vault with more is not tracked completely.
    var maxNotes = 20_000
}

/// The notes of the vault as they were when a turn started.
struct ACPBaseline: Sendable {
    struct Entry: Sendable {
        /// The normalized text, `nil` when it was not kept.
        var text: String?
        var size: Int
        /// The digest of the text (`Hasher` is seeded per process: nobody can make a different text with the same one).
        var digest: Int
    }

    var entries: [String: Entry] = [:]
    /// Every note of the vault is in `entries`: a note that is not there was created. Not so when the scan failed or
    /// hit a limit.
    var isComplete = true

    static func digest(of text: String) -> Int {
        var hasher = Hasher()
        hasher.combine(text)
        return hasher.finalize()
    }

    /// Reads the notes the agent may see. Symbolic links, locked notes, ignored paths, `.note62/` and the folders
    /// excluded from agents are not in the tree or are refused by `AgentNoteAccess`.
    static func capture(access: AgentNoteAccess, limits: ACPChangeLimits) -> ACPBaseline {
        var baseline = ACPBaseline()
        guard let tree = try? access.vault.scan() else {
            baseline.isComplete = false
            return baseline
        }
        if tree.issues.contains(where: { $0.kind == .unreadable }) { baseline.isComplete = false }
        var kept = 0
        for node in tree.notes {
            guard access.canUse(node.path) else { continue }
            if baseline.entries.count >= limits.maxNotes {
                baseline.isComplete = false
                break
            }
            guard let entry = entry(of: node.path, access: access, limits: limits, kept: &kept) else {
                baseline.isComplete = false
                continue
            }
            baseline.entries[node.path] = entry
        }
        return baseline
    }

    static func entry(
        of path: String, access: AgentNoteAccess, limits: ACPChangeLimits, kept: inout Int
    ) -> Entry? {
        do {
            let text = NoteText.normalized(try access.vault.readNote(at: path, maxBytes: limits.maxNoteBytes))
            let size = text.utf8.count
            if kept + size > limits.maxTotalBytes { return Entry(text: nil, size: size, digest: digest(of: text)) }
            kept += size
            return Entry(text: text, size: size, digest: digest(of: text))
        } catch VaultError.fileTooLarge {
            // Compared by size alone.
            let size = (try? access.vault.url(for: path)).flatMap {
                (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size]) as? Int
            }
            return Entry(text: nil, size: size ?? -1, digest: 0)
        } catch VaultError.notUTF8 {
            // Not text: it can only be told apart from a note that was never there.
            return Entry(text: nil, size: -2, digest: 0)
        } catch {
            return nil
        }
    }

    /// The differences between this baseline and the vault now, without what `isOwn` says is a write the user approved.
    func changes(
        access: AgentNoteAccess, limits: ACPChangeLimits, isOwn: (String, String) -> Bool
    ) -> [ACPFileChange] {
        guard let tree = try? access.vault.scan() else { return [] }
        var result: [ACPFileChange] = []
        var seen = Set<String>()
        var kept = 0
        for node in tree.notes where access.canUse(node.path) {
            seen.insert(node.path)
            let known = entries[node.path]
            let current = Self.entry(of: node.path, access: access, limits: limits, kept: &kept)
            guard let current else {
                // Not readable now (not text, too large for the read, a link): reported without a diff.
                if known != nil {
                    result.append(ACPFileChange(path: node.path, kind: .changed, before: nil, after: nil))
                }
                continue
            }
            if let known {
                if let before = known.text, let after = current.text {
                    if before == after { continue }
                } else if known.size == current.size, known.digest == current.digest {
                    continue
                }
                if let before = known.text, let after = current.text {
                    if isOwn(node.path, after) { continue }
                    result.append(ACPFileChange(path: node.path, kind: .modified, before: before, after: after))
                } else {
                    result.append(ACPFileChange(path: node.path, kind: .changed, before: nil, after: nil))
                }
            } else if isComplete, let after = current.text {
                if isOwn(node.path, after) { continue }
                result.append(ACPFileChange(path: node.path, kind: .created, before: nil, after: after))
            } else {
                result.append(ACPFileChange(path: node.path, kind: .changed, before: nil, after: nil))
            }
        }
        for (path, known) in entries where !seen.contains(path) && access.canUse(path) {
            // Gone from the tree; a link or a folder in its place counts as gone as well.
            if let before = known.text {
                result.append(ACPFileChange(path: path, kind: .deleted, before: before, after: nil))
            } else {
                result.append(ACPFileChange(path: path, kind: .changed, before: nil, after: nil))
            }
        }
        return result.sorted { $0.path < $1.path }
    }
}

extension ACPClient {
    /// Remembers the notes before the turn. Runs away from the actor: it reads files.
    func captureBaseline() async {
        let access = access
        let limits = changeLimits
        baseline = await Task.detached { ACPBaseline.capture(access: access, limits: limits) }.value
        settled = [:]
    }

    /// Compares the vault with the baseline and tells what the agent changed with its own tools. A note the user
    /// approved as a proposal of this client is not one of them.
    func settleChanges() async {
        guard let baseline else { return }
        self.baseline = nil
        let access = access
        let limits = changeLimits
        let applied = appliedTexts
        let changes = await Task.detached {
            baseline.changes(access: access, limits: limits) { path, text in applied[path] == text }
        }.value
        guard !changes.isEmpty, !closed else { return }
        for change in changes { settled[change.path] = change }
        eventSink.yield(.changesSettled(changes))
    }

    /// Puts a note the agent changed back as it was before the turn: the earlier text of a modified or deleted note,
    /// and the trash for a created one. Only while the note still is what the diff showed (`conflict` otherwise), so a
    /// later edit of the user is never overwritten. Nothing outside the vault, no hidden path (`.note62/`, locked
    /// notes, excluded folders) and no link is touched.
    public func revert(path: String) throws {
        guard let change = settled[path], change.isRevertible, access.canUse(path) else {
            throw ACPRevertError.notAvailable
        }
        let vault = access.vault
        do {
            switch change.kind {
            case .modified:
                try vault.replaceNote(change.before ?? "", at: path, ifUnchangedFrom: change.after ?? "")
            case .deleted:
                guard !access.isPresent(path), !access.isPresent(path + Vault.lockedSuffix) else {
                    throw VaultError.conflict(path)
                }
                try vault.createFile(Data((change.before ?? "").utf8), at: path)
            case .created:
                let current = try vault.readNote(at: path, maxBytes: configuration.maxReadBytes)
                guard NoteText.normalized(current) == change.after else { throw VaultError.conflict(path) }
                try vault.moveToTrash(path)
            case .changed:
                throw ACPRevertError.notAvailable
            }
        } catch VaultError.conflict, VaultError.alreadyExists, VaultError.notFound {
            throw ACPRevertError.conflict
        } catch let error as ACPRevertError {
            throw error
        } catch {
            throw ACPRevertError.failed
        }
        settled[path] = nil
        // What was put back is not a write of the agent.
        appliedTexts[path] = nil
    }

    /// What the last turn changed and has not been undone.
    public var settledChanges: [ACPFileChange] { settled.values.sorted { $0.path < $1.path } }
}

extension ACPClient {
    /// Test hook: smaller limits of the tracker.
    func setChangeLimits(maxNotes: Int) { changeLimits.maxNotes = maxNotes }
}
