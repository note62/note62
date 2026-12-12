import Foundation
import VaultKit

/// The folders Settings offers for a role of a folder (docs/01, "Role složek").
public enum RoleFolderChoices {
    /// The folders at the root of the vault that hold notes: no hidden or system ones, no links, none ignored by the
    /// rules of the vault and not the folder of the attachments.
    public static func topLevelFolders(of vault: Vault) -> [String] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let urls =
            (try? FileManager.default.contentsOfDirectory(
                at: vault.rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls.filter {
            let values = try? $0.resourceValues(forKeys: Set(keys))
            let name = $0.lastPathComponent
            return values?.isDirectory == true && values?.isSymbolicLink != true
                && name.caseInsensitiveCompare(AttachmentNaming.folderName) != .orderedSame
                && !vault.ignoreRules.isIgnored(name, isDirectory: true)
        }
        .map(\.lastPathComponent)
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// The commands of the daily notes. The app shows them (menu, palette, ribbon) as ``VaultSession/dailyNoteCommands``
/// says: none while the role Journal is "Don't use".
public enum DailyNoteCommand: CaseIterable, Sendable {
    case today
    case previousDay
    case nextDay

    @MainActor public func perform(in session: VaultSession) async {
        switch self {
        case .today: await session.openDailyNote()
        case .previousDay: await session.openAdjacentDailyNote(-1)
        case .nextDay: await session.openAdjacentDailyNote(1)
        }
    }
}

extension VaultSession {
    /// The commands of the daily notes that are on offer: all of them, or none when the daily notes are off.
    public var dailyNoteCommands: [DailyNoteCommand] { dailyNotesEnabled ? DailyNoteCommand.allCases : [] }
}
