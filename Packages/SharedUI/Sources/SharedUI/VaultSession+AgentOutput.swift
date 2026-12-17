import AgentKit
import Foundation
import VaultKit

/// Why a note of the agent was not written to its folder (besides the errors of a quick capture).
public enum AgentOutputError: Error, Equatable, Sendable {
    /// The folder is not a path of the vault (no name in it, a `.` or `..` in it, or a path the vault cannot hold such
    /// as `.note62`). A leading or doubled `/` is not an error: `/Work//Bots/` is `Work/Bots`.
    case invalidFolder(String)
    /// The folder is one the agent never sees (the settings exclude it, or it is ignored or internal), so nothing
    /// is written to it.
    case excludedFolder(String)
}

extension VaultSession {
    /// The name of the folder of the agent in the Inbox folder.
    public static let agentOutputFolderName = "Agent"

    /// The folder of the notes of the agent when the settings name none: `Agent` in the Inbox folder (the one with
    /// the role Inbox, else `Inbox`), so `Inbox/Agent` by default.
    public var defaultAgentOutputFolder: String { Self.defaultAgentOutputFolder(in: vault) }

    /// The default folder of the notes of the agent in `vault` (the settings have no session).
    public static func defaultAgentOutputFolder(in vault: Vault) -> String {
        VaultPath.join(vault.folder(for: .inbox) ?? QuickCapture.fallbackInboxFolder, agentOutputFolderName)
    }

    /// The folder the notes of the agent go to: the one of the settings, the default one when there is none.
    public func agentOutputFolder(setting: String?) -> String {
        guard let setting, !setting.trimmingCharacters(in: .whitespaces).isEmpty else {
            return defaultAgentOutputFolder
        }
        return AgentSettingsModel.normalizedFolder(setting) ?? setting
    }

    /// Saves the text of an output of the agent (a conversation) as a new note `name` (without `.md`) in the folder
    /// `folder` of the settings (the default one for `nil`, see ``agentOutputFolder(setting:)``). A folder that is
    /// missing is created. The note is written like a quick capture: a taken name gets a number, a protected folder
    /// gets an encrypted note, and a file that is there is never replaced. The note is not opened.
    ///
    /// - Parameter excludedFolders: the folders the agent never sees (`AgentSettings.excludedFolders`); a folder in
    ///   them, or inside one, is refused.
    /// - Throws: ``AgentOutputError`` for a folder that is not valid or is excluded (nothing is written),
    ///   ``QuickCaptureError`` otherwise.
    @discardableResult
    public func saveAgentOutput(
        name: String, text: String, folder: String?, excludedFolders: [String] = []
    ) async throws -> CapturedNote {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuickCaptureError.empty }
        let target = agentOutputFolder(setting: folder)
        guard let normalized = AgentSettingsModel.normalizedFolder(target),
            (try? vault.url(for: VaultPath.join(normalized, "x.md"))) != nil
        else { throw AgentOutputError.invalidFolder(target) }
        let access = AgentNoteAccess(vault: vault, excludedFolders: excludedFolders)
        guard !access.isHidden(normalized, isDirectory: true) else { throw AgentOutputError.excludedFolder(normalized) }
        return CapturedNote(
            path: try await writeCapturedNote(title: name, text: text, folder: normalized), attachments: [])
    }
}
