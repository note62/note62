import Foundation
import IndexKit
import SyncKit
import VaultKit

/// What the app keeps under the ID of a vault outside its support folder, moved when the vault adopts the shared ID
/// of its server (#1008, `docs/06-sync.md`, "Shared vault ID"). `VaultIDAdoption` (VaultKit) moves `vault.json` and
/// the support folder; this moves the rest.
///
/// - `UserDefaults` (``defaultsStep(_:)``, a journaled step): every key that names the vault (`workspace.<ID>`,
///   `notes.recent.<ID>`, `trash.swept.<ID>`, `showsAttachmentFolders.<ID>`, `git.syncNotice.<ID>`,
///   `cssSnippets.enabled.<ID>`, the agent settings of the vault, ...), values that are the ID (the last vault, the
///   dismissed offers), dictionaries by the ID (the journals offered in Shortcuts) and the remembered vaults.
/// - The Keychain (``copySecrets(from:to:sync:)``, ``removeSecrets(of:sync:)``): the secret and the header values of
///   the sync account and the key of an encrypted vault. They are copied before the journal is written and the old
///   ones removed after the adoption ended, so every crash leaves a working secret under the ID `vault.json` has.
public enum VaultIDAdoptionSupport {
    /// The journaled step for `defaults`. Idempotent: a key already moved is not there any more. A key the new ID
    /// already has keeps its value (the old one is dropped).
    public static func defaultsStep(_ defaults: UserDefaults) -> VaultIDAdoption.Step {
        let box = DefaultsBox(defaults: defaults)
        return { from, to in renameDefaults(box.defaults, from: from, to: to) }
    }

    /// The journaled step for the index of the vault, which moved with the support folder: it keeps the text read
    /// from attachments and the embeddings instead of being built anew for "another vault". A damaged index is
    /// built anew when the vault opens anyway, so it never holds the adoption back.
    public static func indexStep(applicationSupport: URL) -> VaultIDAdoption.Step {
        { from, to in
            let folder = applicationSupport.appendingPathComponent("Note62", isDirectory: true)
                .appendingPathComponent(VaultSupportFolder.name(for: to), isDirectory: true)
                .appendingPathComponent("index", isDirectory: true)
            try? VaultIndex.replaceVaultID(from: from, to: to, in: folder)
        }
    }

    /// `UserDefaults` is thread-safe (Apple's documentation), but not marked `Sendable` in every SDK.
    private struct DefaultsBox: @unchecked Sendable {
        let defaults: UserDefaults
    }

    static func renameDefaults(_ defaults: UserDefaults, from: UUID, to: UUID) {
        let pairs = [
            (from.uuidString, to.uuidString), (from.uuidString.lowercased(), to.uuidString.lowercased()),
        ]
        func renamed(_ text: String) -> String {
            pairs.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        }
        func renamedValue(_ value: Any) -> Any? {
            if let text = value as? String, pairs.contains(where: { $0.0 == text }) { return renamed(text) }
            if let list = value as? [String], list.contains(where: { item in pairs.contains { $0.0 == item } }) {
                var seen = Set<String>()
                return list.map(renamed).filter { seen.insert($0).inserted }
            }
            // Values by the ID (the journals offered in Shortcuts); one the new ID has already stays.
            if var values = value as? [String: Any], pairs.contains(where: { values[$0.0] != nil }) {
                for (old, new) in pairs {
                    guard let moved = values.removeValue(forKey: old) else { continue }
                    if values[new] == nil { values[new] = moved }
                }
                return values
            }
            return nil
        }
        for (key, value) in defaults.dictionaryRepresentation() {
            let newKey = renamed(key)
            if newKey != key {
                if defaults.object(forKey: newKey) == nil { defaults.set(renamedValue(value) ?? value, forKey: newKey) }
                defaults.removeObject(forKey: key)
            } else if let newValue = renamedValue(value) {
                defaults.set(newValue, forKey: key)
            }
        }
        UserDefaultsVaultStore.replaceVaultID(from: from, to: to, in: defaults)
    }

    /// Copies the secrets of the vault `from` to `to`; what `from` has not is left alone.
    ///
    /// When `to` has a sync account already (a support folder of that ID from earlier), its account wins the merge
    /// of the folders, so its secrets, headers and key stay with it: they belong to that account.
    public static func copySecrets(from: UUID, to: UUID, sync: SyncServices) async throws {
        guard sync.accounts.load(vault: to) == nil else { return }
        if let secret = try await sync.credentials.secret(for: from) {
            try await sync.credentials.setSecret(secret, for: to)
        }
        let headers = try await sync.credentials.headerValues(for: from)
        if !headers.isEmpty { try await sync.credentials.setHeaderValues(headers, for: to) }
        if let key = try await sync.keys.loadKey(account: AdapterPreparation.keyAccount(from)) {
            try await sync.keys.saveKey(key, account: AdapterPreparation.keyAccount(to))
        }
    }

    /// Removes the secrets of an ID no vault has any more. Only after the adoption ended: until then they are what
    /// the vault uses.
    public static func removeSecrets(of vault: UUID, sync: SyncServices) async {
        try? await sync.credentials.removeSecret(for: vault)
        try? await sync.credentials.setHeaderValues([:], for: vault)
        try? await sync.keys.removeKey(account: AdapterPreparation.keyAccount(vault))
    }
}

extension UserDefaultsVaultStore {
    /// Gives the remembered vault `from` the ID `to` (the same folder). One entry stays when `to` is listed too.
    nonisolated static func replaceVaultID(from: UUID, to: UUID, in defaults: UserDefaults) {
        guard let data = defaults.data(forKey: recentsKey),
            let list = try? JSONDecoder().decode([RecentVault].self, from: data),
            list.contains(where: { $0.id == from })
        else { return }
        defaults.set(try? JSONEncoder().encode(RecentVault.replacingID(from, with: to, in: list)), forKey: recentsKey)
    }
}

extension RecentVault {
    /// `list` with the vault `from` named `to`; of two entries of `to` the one opened last stays.
    static func replacingID(_ from: UUID, with to: UUID, in list: [RecentVault]) -> [RecentVault] {
        var result: [RecentVault] = []
        for var entry in list.sorted(by: { $0.lastOpened > $1.lastOpened }) {
            if entry.id == from { entry.id = to }
            if !result.contains(where: { $0.id == entry.id }) { result.append(entry) }
        }
        return result
    }
}
