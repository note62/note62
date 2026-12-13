import Foundation
import VaultKit

/// The link to the note of a task in a list of tasks (docs/07, docs/09): `<parent folder>/<note name>`, only the
/// name for a note in the root of the vault. Only the immediate parent folder is shown, the whole path is for the
/// tooltip and VoiceOver.
public struct TaskNoteLink: Hashable, Sendable {
    /// The name of the immediate parent folder; `nil` for a note in the root of the vault.
    public let folder: String?
    /// The name of the note without `.md`.
    public let name: String
    /// The path of the note from the root of the vault without `.md` (`Projects/Work/Plan`).
    public let fullPath: String

    public init(notePath: String) {
        let parts = notePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let last = parts.last ?? notePath
        name = Self.withoutExtension(last)
        folder = parts.count >= 2 ? parts[parts.count - 2] : nil
        fullPath = (parts.dropLast() + [name]).joined(separator: "/")
    }

    /// The folder with its trailing slash (`Projects/`), the part that gives way when there is no room.
    public var folderPrefix: String? { folder.map { $0 + "/" } }

    /// The whole text of the link (`Projects/New app`).
    public var text: String { (folderPrefix ?? "") + name }

    private static func withoutExtension(_ file: String) -> String {
        file.hasSuffix(".md") ? String(file.dropLast(3)) : file
    }
}

extension TaskViewRow {
    /// The link to the note of the task, shown in every row of every view.
    public var noteLink: TaskNoteLink { TaskNoteLink(notePath: notePath) }
}
