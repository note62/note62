import AgentKit
import EditorKit
import Foundation
import IndexKit
import VaultKit

// The badges used before, which the slash menu of the editor offers (docs/03, "Štítek (badge)").

extension VaultSession {
    /// The badges of the vault the editor may offer, the most used and then the most recent first. Asked while the
    /// user types behind `/`: the ranking is kept until the index or the excluded folders change, and only the notes
    /// of the rows that are offered are looked at on the disk.
    func editorBadges() -> [EditorBadge] {
        let access = BadgeSources.access(vault: vault, preferences: preferences)
        if badgeRanking?.excluded != access.excludedFolders {
            badgeRanking = BadgeRanking(
                excluded: access.excludedFolders, candidates: BadgeSources.ranked(badgeUses, counted: access.canUse))
        }
        return BadgeSources.offered(
            badgeRanking?.candidates ?? [], limit: EditorSession.usedBadgeLimit, present: access.canUseNow)
    }
}

/// A badge with the notes that use it.
struct BadgeCandidate: Equatable {
    var badge: EditorBadge
    var paths: [String]
}

struct BadgeRanking {
    /// The folders excluded in the settings when it was made.
    var excluded: [String]
    var candidates: [BadgeCandidate]
}

enum BadgeSources {
    /// What the badges may be taken from. The one place that decides it: never from a locked note, an ignored folder
    /// or a folder the person excluded in the settings, whatever it was excluded for (agents, Spotlight). `canUse`
    /// judges the path alone, `canUseNow` also looks at the file (the index follows the disk with a delay, so a note
    /// that was just locked, also in place, must not be served).
    static func access(vault: Vault, preferences: UserDefaults?) -> AgentNoteAccess {
        var folders: [String] = []
        if let preferences {
            let store = UserDefaultsAgentSettingsStore(defaults: preferences)
            // The settings that apply to the vault, as `AgentSettingsModel.settings(for:)` gives them.
            let agents =
                store.loadOverride(for: vault.id)
                ?? (store.legacyVaultsMigrated() ? .forNewVault : store.load())
            folders = agents.excludedFolders + SpotlightSettingsStore.load(preferences).excludedFolders
        }
        return AgentNoteAccess(
            vault: vault, excludedFolders: folders.filter { !$0.isEmpty }, closesJournals: false)
    }

    /// One entry for a text and a color: by the number of uses, then by the newest note that has it.
    static func ranked(_ uses: [BadgeUse], counted: (String) -> Bool) -> [BadgeCandidate] {
        struct Key: Hashable {
            var text: String
            var color: String
        }
        struct Total {
            var uses = 0
            var newest = Date.distantPast
            var paths: [String] = []
        }
        var notes: [String: Bool] = [:]
        var totals: [Key: Total] = [:]
        for use in uses {
            let isCounted = notes[use.path] ?? counted(use.path)
            notes[use.path] = isCounted
            guard isCounted else { continue }
            let key = Key(text: use.text, color: use.color)
            var total = totals[key] ?? Total()
            total.uses += use.uses
            total.newest = max(total.newest, use.modified)
            total.paths.append(use.path)
            totals[key] = total
        }
        return totals.sorted { left, right in
            if left.value.uses != right.value.uses { return left.value.uses > right.value.uses }
            if left.value.newest != right.value.newest { return left.value.newest > right.value.newest }
            return (left.key.text, left.key.color) < (right.key.text, right.key.color)
        }.compactMap { key, total in
            BadgeColor(rawValue: key.color).map {
                BadgeCandidate(badge: EditorBadge(text: key.text, color: $0), paths: total.paths)
            }
        }
    }

    /// The first `limit` candidates that a note still shows; `present` is not asked about the rest.
    static func offered(_ candidates: [BadgeCandidate], limit: Int, present: (String) -> Bool) -> [EditorBadge] {
        var badges: [EditorBadge] = []
        for candidate in candidates {
            if badges.count >= limit { break }
            if candidate.paths.contains(where: present) { badges.append(candidate.badge) }
        }
        return badges
    }
}
