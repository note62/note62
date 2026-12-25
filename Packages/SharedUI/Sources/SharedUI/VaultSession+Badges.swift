import AgentKit
import EditorKit
import Foundation
import IndexKit
import VaultKit

// The badges used before, which the slash menu of the editor offers (docs/03, "Štítek (badge)").

extension VaultSession {
    /// The badges of the vault the editor may offer, the most used and then the most recent first. Asked while the
    /// slash menu is open, so that a changed exclusion counts at once.
    func editorBadges() -> [EditorBadge] {
        BadgeSources.ranked(badgeUses, allowed: BadgeSources.allowed(vault: vault, preferences: preferences))
    }
}

enum BadgeSources {
    /// Whether the badges of the note at a path may be offered. The one place that decides it: never from a locked
    /// note, an ignored folder or a folder the person excluded in the settings, whatever it was excluded for (agents,
    /// Spotlight).
    static func allowed(vault: Vault, preferences: UserDefaults?) -> (String) -> Bool {
        var folders: [String] = []
        if let preferences {
            let store = UserDefaultsAgentSettingsStore(defaults: preferences)
            // The settings that apply to the vault, as `AgentSettingsModel.settings(for:)` gives them.
            let agents =
                store.loadOverride(for: vault.id)
                ?? (store.legacyVaultsMigrated() ? .forNewVault : store.load())
            folders = agents.excludedFolders + SpotlightSettingsStore.load(preferences).excludedFolders
        }
        let access = AgentNoteAccess(vault: vault, excludedFolders: folders.filter { !$0.isEmpty })
        return { path in
            // The index follows the disk with a delay: a note that was just locked is not there as a plain file.
            guard !access.isHidden(path), let url = try? vault.url(for: path) else { return false }
            return FileManager.default.fileExists(atPath: url.path)
                && !FileManager.default.fileExists(atPath: url.path + Vault.lockedSuffix)
        }
    }

    /// One entry for a text and a color: by the number of uses, then by the newest note that has it.
    static func ranked(_ uses: [BadgeUse], allowed: (String) -> Bool) -> [EditorBadge] {
        struct Key: Hashable {
            var text: String
            var color: String
        }
        var notes: [String: Bool] = [:]
        var totals: [Key: (uses: Int, newest: Date)] = [:]
        for use in uses {
            let isAllowed = notes[use.path] ?? allowed(use.path)
            notes[use.path] = isAllowed
            guard isAllowed else { continue }
            let key = Key(text: use.text, color: use.color)
            let total = totals[key] ?? (0, .distantPast)
            totals[key] = (total.uses + use.uses, max(total.newest, use.modified))
        }
        return totals.sorted { left, right in
            if left.value.uses != right.value.uses { return left.value.uses > right.value.uses }
            if left.value.newest != right.value.newest { return left.value.newest > right.value.newest }
            return (left.key.text, left.key.color) < (right.key.text, right.key.color)
        }.compactMap { key, _ in
            BadgeColor(rawValue: key.color).map { EditorBadge(text: key.text, color: $0) }
        }
    }
}
