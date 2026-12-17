import AppKit
import SharedUI
import VaultKit

extension PaletteCommand {
    /// The palette command that offers the recommended `.gitignore` for a vault in a Git repository (docs/02). It
    /// only ever runs on request and asks first; nothing is written without a click on the button.
    @MainActor static func gitIgnore(_ session: VaultSession) -> PaletteCommand {
        PaletteCommand(id: "gitIgnore", title: String(localized: "Set Up .gitignore for Git")) {
            GitIgnoreAction.run(vault: session.vault)
        }
    }
}

@MainActor
enum GitIgnoreAction {
    static func run(vault: Vault) {
        Task {
            let state = await Task.detached { vault.gitIgnoreState() }.value
            switch state {
            case .complete:
                inform(
                    String(localized: ".gitignore is complete"),
                    String(localized: "It already has every line Note62 recommends."))
            case .unreadable:
                inform(
                    String(localized: "The .gitignore cannot be changed"),
                    String(localized: "It is not a plain text file or it is a link. Note62 leaves it as it is."))
            case .absent:
                let lines = GitIgnoreRecommendation.lines.joined(separator: "\n")
                guard
                    confirm(
                        String(localized: "Create a .gitignore?"),
                        String(
                            localized: """
                                Note62 never commits anything. This keeps notes, roles, favorites, views and settings in Git, \
                                not the trash, temporary files, lock files and keys:
                                \(lines)
                                """), button: String(localized: "Create"))
                else { return }
                await apply(vault)
            case .incomplete(let missing):
                let lines = missing.joined(separator: "\n")
                guard
                    confirm(
                        String(localized: "Add lines to .gitignore?"),
                        String(
                            localized:
                                "Your own lines stay as they are. Only the missing ones are added at the end:\n\(lines)"
                        ), button: String(localized: "Add Lines"))
                else { return }
                await apply(vault)
            }
        }
    }

    private static func apply(_ vault: Vault) async {
        let failure = await Task.detached { () -> Error? in
            do {
                try vault.applyRecommendedGitIgnore()
                return nil
            } catch {
                return error
            }
        }.value
        if let failure {
            inform(String(localized: "The .gitignore could not be saved"), failure.localizedDescription)
        }
    }

    private static func inform(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    private static func confirm(_ title: String, _ text: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
