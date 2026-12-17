import Foundation
import Observation

/// Remembers, per vault, the access to the folder above it that holds `.git` (sandbox, docs/11-distribuce.md). The app
/// implements it with a security-scoped bookmark; tests use a fake.
@MainActor
public protocol GitAccessStoring: AnyObject {
    /// Starts the access to the saved folder, if the user granted one for this vault.
    func openGrant(forVault vault: URL)
    /// Ends the access started by `openGrant`.
    func closeGrant()
    /// Saves the folder the user chose (and starts the access to it).
    func saveGrant(_ folder: URL, forVault vault: URL)
    /// The user refused: Git stays off for this vault and nobody asks again.
    func isDeclined(forVault vault: URL) -> Bool
    func setDeclined(forVault vault: URL)
}

/// The nearest parent folder of a vault that holds `.git`. Only the existence of the entry is checked, its content is
/// not read (a sandbox lets an app see that a path exists, not read it).
public enum GitRepositoryFolder {
    public static func above(vault: URL, fileManager: FileManager = .default) -> URL? {
        var folder = vault.standardizedFileURL.deletingLastPathComponent()
        while folder.path != "/" {
            if fileManager.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder }
            folder = folder.deletingLastPathComponent()
        }
        return nil
    }
}

/// What the window knows about the Git repository of its vault. Passive: it reads the state, never writes. A refresh
/// runs the reads off the main thread (libgit2 calls are `async`); several requests during one read become one more.
@MainActor
@Observable
public final class GitStateModel {
    public enum Availability: Equatable, Sendable {
        /// Not looked yet.
        case unknown
        /// The vault is in no (readable) repository: nothing is shown.
        case noRepository
        case available
        /// A parent folder holds `.git` but cannot be read: the app asks once for access to this folder.
        case needsAccess(folder: URL)
    }

    public private(set) var snapshot: GitStatusSnapshot?
    public private(set) var availability = Availability.unknown

    @ObservationIgnored private let locator: any GitRepositoryLocating
    @ObservationIgnored private let access: (any GitAccessStoring)?
    @ObservationIgnored private var vault: URL?
    @ObservationIgnored private var reader: (any GitStateReading)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false

    public init(locator: any GitRepositoryLocating = LibGit2Locator(), access: (any GitAccessStoring)? = nil) {
        self.locator = locator
        self.access = access
    }

    /// The reader of the repository for the history and the comparison; `nil` outside a (readable) repository.
    public var repositoryReader: (any GitStateReading)? { availability == .available ? reader : nil }

    /// Starts following the repository of `vault` (the window opened or the vault changed).
    public func attach(vault: URL) {
        detach()
        self.vault = vault
        access?.openGrant(forVault: vault)
    }

    public func detach() {
        generation += 1
        access?.closeGrant()
        vault = nil
        reader = nil
        snapshot = nil
        availability = .unknown
    }

    /// Reads HEAD and the status again. Never blocks the main thread; a request during a read runs once more after it.
    public func refresh() async {
        if running {
            again = true
            return
        }
        running = true
        defer { running = false }
        repeat {
            again = false
            await readOnce()
        } while again
    }

    private func readOnce() async {
        guard let vault else { return }
        let started = generation
        if reader == nil {
            let found = await locator.repository(forVault: vault)
            // The vault may have changed while the repository was looked for: that result is not ours.
            guard started == generation else { return }
            reader = found
        }
        guard let reader else {
            snapshot = nil
            if let folder = GitRepositoryFolder.above(vault: vault), access?.isDeclined(forVault: vault) == false {
                availability = .needsAccess(folder: folder)
            } else {
                availability = .noRepository
            }
            return
        }
        do {
            let next = try await GitStatusSnapshot.read(from: reader)
            guard started == generation else { return }
            if next != snapshot { snapshot = next }
            availability = .available
        } catch {
            guard started == generation else { return }
            // The repository went away or cannot be read now: look for it again next time.
            self.reader = nil
            snapshot = nil
            availability = .noRepository
        }
    }

    /// The user chose the folder of the repository. Ignored when it does not hold the vault.
    public func grantAccess(folder: URL) async {
        guard let vault else { return }
        let root = folder.standardizedFileURL.path
        guard vault.standardizedFileURL.path.hasPrefix(root == "/" ? "/" : root + "/") else { return }
        access?.saveGrant(folder, forVault: vault)
        reader = nil
        await refresh()
    }

    /// The user refused: Git stays off for this vault.
    public func declineAccess() {
        guard let vault else { return }
        access?.setDeclined(forVault: vault)
        availability = .noRepository
    }
}
