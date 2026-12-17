import CryptoKit
import Foundation
import GitKit

/// Keeps the access to the folder above a vault that holds `.git` (docs/11-distribuce.md, "Sandbox"): a second
/// security-scoped bookmark beside the one of the vault, and the refusal of the user. Both are per device, in
/// `UserDefaults`, and never in `.note62/`.
@MainActor
final class GitAccessBookmarks: GitAccessStoring {
    private let defaults: UserDefaults
    private var open: URL?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(_ kind: String, _ vault: URL) -> String {
        let digest = SHA256.hash(data: Data(vault.standardizedFileURL.path.utf8))
        return "git.\(kind)." + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func openGrant(forVault vault: URL) {
        closeGrant()
        guard let data = defaults.data(forKey: key("bookmark", vault)) else { return }
        var stale = false
        guard
            let folder = try? URL(
                resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil,
                bookmarkDataIsStale: &stale),
            folder.startAccessingSecurityScopedResource()
        else { return }
        open = folder
        if stale { store(folder, forVault: vault) }
    }

    func closeGrant() {
        open?.stopAccessingSecurityScopedResource()
        open = nil
    }

    func saveGrant(_ folder: URL, forVault vault: URL) {
        closeGrant()
        store(folder, forVault: vault)
        if folder.startAccessingSecurityScopedResource() { open = folder }
    }

    private func store(_ folder: URL, forVault vault: URL) {
        guard let data = try? folder.bookmarkData(options: .withSecurityScope) else { return }
        defaults.set(data, forKey: key("bookmark", vault))
    }

    func isDeclined(forVault vault: URL) -> Bool { defaults.bool(forKey: key("declined", vault)) }

    func setDeclined(forVault vault: URL) { defaults.set(true, forKey: key("declined", vault)) }
}
