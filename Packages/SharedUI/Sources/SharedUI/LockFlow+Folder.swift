import Foundation
import VaultKit

/// How many notes and other files protecting a folder encrypts (docs/16).
public struct FolderScope: Equatable, Sendable {
    public var notes: Int
    public var files: Int
}

extension LockFlowModel {
    /// What protecting the folder encrypts, `nil` for a note or before the plan is read. A shared attachment counts
    /// when a copy of it is encrypted.
    public var folderScope: FolderScope? {
        guard let folderNotes else { return nil }
        let copies = sharedChoice == .copy ? plan.shared.filter { !plan.included.contains($0.path) }.count : 0
        return FolderScope(notes: folderNotes, files: plan.exclusive.count + copies)
    }

    /// What the dialog of a folder says before anything is changed: how much is encrypted and which files are not.
    public var folderNotices: [String] {
        guard let scope = folderScope else { return [] }
        var lines = [Self.count(scope)].compactMap { $0 }
        if !plan.moving.isEmpty {
            let names = Self.names(plan.moving)
            lines.append(
                String(
                    localized:
                        "Files that only entries of a journal use move into its folder (\(plan.moving.count)): \(names)"
                ))
        }
        if !plan.usedOutside.isEmpty {
            let names = Self.names(plan.usedOutside)
            lines.append(
                String(
                    localized:
                        "Files that notes outside the folder use stay readable (\(plan.usedOutside.count)): \(names)"))
        }
        if !plan.tooLarge.isEmpty {
            let names = Self.names(plan.tooLarge)
            lines.append(String(localized: "Files over 50 MB stay readable (\(plan.tooLarge.count)): \(names)"))
        }
        return lines
    }

    /// How much is encrypted, `nil` when there is nothing.
    private static func count(_ scope: FolderScope) -> String? {
        switch (scope.notes, scope.files) {
        case (0, 0): nil
        case (let notes, 0): String(localized: "\(notes) notes will be encrypted.")
        case (0, let files): String(localized: "\(files) files will be encrypted.")
        case (let notes, let files):
            String(localized: "\(notes) notes and \(files) other files will be encrypted.")
        }
    }

    func readableNotes(inFolder path: String) -> Int? {
        guard let folder = session.root.item(at: path) else { return nil }
        return AttachmentProtection.notes(in: folder, where: { !$0.isLocked }).count
    }

    /// The first names of a list, for a sentence.
    private static func names(_ paths: [String]) -> String {
        let first = paths.prefix(3).map { VaultPath.name(of: $0) }.joined(separator: ", ")
        return paths.count > 3 ? first + ", …" : first
    }
}
