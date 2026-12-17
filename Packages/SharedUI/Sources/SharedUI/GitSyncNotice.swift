import Foundation
import Observation
import VaultKit

/// Remembers for which vaults the notice about Git and synchronization was shown (docs/06). Per device, like the
/// other state that belongs to this Mac and not to the vault.
@MainActor
public protocol GitSyncNoticeStore: AnyObject {
    func wasShown(vault: UUID) -> Bool
    func markShown(vault: UUID)
}

/// Keeps it in `UserDefaults`, one flag per vault.
@MainActor
public final class UserDefaultsGitSyncNoticeStore: GitSyncNoticeStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func wasShown(vault: UUID) -> Bool { defaults.bool(forKey: key(vault)) }

    public func markShown(vault: UUID) { defaults.set(true, forKey: key(vault)) }

    private func key(_ vault: UUID) -> String { "git.syncNotice.\(vault.uuidString)" }
}

/// The notice that the synchronization of Note62 and Git may change the same files (docs/06, issue 592). It is shown
/// once per vault, when the synchronization is on and the vault lies in a Git repository (its own or a parent's).
/// Finding the repository is only a look for the `.git` folder or file above the vault; nothing in it is read.
@MainActor
@Observable
public final class GitSyncNotice {
    /// The notice is on screen until it is dismissed.
    public private(set) var isShown = false

    @ObservationIgnored private let vault: UUID
    @ObservationIgnored private let root: URL
    @ObservationIgnored private let store: (any GitSyncNoticeStore)?
    @ObservationIgnored private let detect: @Sendable (URL) -> Bool
    @ObservationIgnored private var checking = false

    /// - Parameters:
    ///   - store: without one (tests, tools) the notice never appears.
    ///   - detect: whether a folder lies in a repository (tests keep the search in a temporary folder).
    public init(
        vault: UUID, root: URL, store: (any GitSyncNoticeStore)?,
        detect: @escaping @Sendable (URL) -> Bool = { GitRepositoryLocator.repositoryRoot(containing: $0) != nil }
    ) {
        self.vault = vault
        self.root = root
        self.store = store
        self.detect = detect
    }

    /// Shows the notice when it is due: the synchronization is on, the vault is in a repository and the notice was
    /// not shown for this vault before. The moment it appears is remembered, so it comes once even when the app is
    /// quit before it is dismissed.
    public func evaluate(syncEnabled: Bool) async {
        guard syncEnabled, !isShown, !checking, let store, !store.wasShown(vault: vault) else { return }
        checking = true
        defer { checking = false }
        let root = root
        let detect = detect
        let inRepository = await OffMain.job { detect(root) }.value
        // The view went away or the synchronization was switched off while the folders were looked at: the notice
        // was not seen, so it is not used up.
        guard !Task.isCancelled, inRepository, !store.wasShown(vault: vault) else { return }
        store.markShown(vault: vault)
        isShown = true
    }

    public func dismiss() { isShown = false }
}
