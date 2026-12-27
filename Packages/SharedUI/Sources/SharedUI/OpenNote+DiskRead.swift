import Foundation
import VaultKit

extension OpenNote {
    /// The `.n62lock` at the end of the path as it is written there (the check ignores case, like the tree does), or
    /// an empty string for a file whose text is not encrypted.
    nonisolated static func lockedSuffix(of path: String) -> String {
        LockedNoteName.holdsLockedText(VaultPath.name(of: path)) ? String(path.suffix(Vault.lockedSuffix.count)) : ""
    }

    /// What a read of the file found. The reader runs off the main thread and must not move what the writer checks
    /// against (a hash, a baseline): `adopt` does that, and the editor calls it on the main actor only when it takes
    /// the version in (see the invariants below).
    public struct DiskRead: Sendable, ExpressibleByStringLiteral {
        public let text: String
        let adopt: (@Sendable () -> Void)?

        public init(_ text: String, adopt: (@Sendable () -> Void)? = nil) {
            // The editor works with `\n` only; the form of the file (CRLF, BOM) is restored by the write.
            self.text = NoteText.withLineFeeds(text)
            self.adopt = adopt
        }

        public init(stringLiteral value: String) { self.init(value) }
    }

    // Who may move what the next write is checked against ("the baseline of the file"), and when:
    //
    // | State                    | Baseline of the file moves                                | Never                      |
    // |--------------------------|-----------------------------------------------------------|----------------------------|
    // | idle, dirty              | own write that stored text (queue, then `saved` / flush)  | a reader                   |
    // | write refused, read out  | nothing (a reader only returns text and `adopt`)          | a reader, a second write   |
    // | read arrived, current    | `settleChangedDisk` then `adopt` (editor took it in)      | a read of an older state   |
    // | read arrived, overtaken  | nothing (generation differs: it is dropped)               | `adopt`, `settleChangedDisk`|
    // | conflict open            | `resolveConflict` runs the `adopt` of the version shown   | a newer unseen version     |
    // | writeBlocked             | `releaseBlock` after the watcher reports a new state      | any write or `adopt`       |
    // | closed                   | nothing; the copy never touches the file                  | anything                   |
    //
    // Everything that moves the baseline (`stateChanged()`, `settleChangedDisk`, `adopt`) runs on the main actor.
}
