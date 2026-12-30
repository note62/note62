import Foundation
import VaultKit

/// Which folder a sync state describes (``SyncState/folder``). Two folders of one device can have the same vault ID (a
/// copy takes `vault.json` with it) and so the same place for the state. What is missing in one of them was not
/// deleted in the other: a state decides only for its own folder.
///
/// A folder is known by its number on its volume, which stays when it is moved or renamed and when a disk is
/// connected again, and which a copy never has.
public struct SyncedFolder: Codable, Sendable, Equatable {
    /// The UUID of the volume, when it has one. Small volumes have the same low numbers.
    var volume: String?
    /// The number (inode) of the folder; `nil` on a volume whose numbers do not last (exFAT, a network share).
    var number: UInt64?
    /// Where the folder is. Inside the container of the app (iOS) from its root, with `~`: the container can move.
    var path: String
    /// The number of the folder the state itself is in.
    var stateNumber: UInt64?

    /// The folder of an open vault. `container` is the folder that the system moves and restores as a whole, together
    /// with the sync states.
    init(vault: Vault, container: URL? = Self.appContainer) {
        #if canImport(Darwin)
        let values = try? vault.rootURL.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeSupportsPersistentIDsKey])
        volume = values?.volumeUUIDString
        number = values?.volumeSupportsPersistentIDs == false ? nil : vault.rootFileNumber
        #else
        number = vault.rootFileNumber
        #endif
        path = Self.realPath(vault.rootURL)
        if let container {
            let prefix = Self.realPath(container) + "/"
            if path.hasPrefix(prefix) { path = "~/" + path.dropFirst(prefix.count) }
        }
    }

    /// Whether `other`, the folder that is open now, is this one. What cannot be told is another folder: then nothing
    /// is deleted.
    func isSame(as other: SyncedFolder) -> Bool {
        // The container came back as a whole (a restore from a backup): the folder and the state are both new, and they
        // belong together. A state that stayed while the folder in its place is new says nothing about that folder.
        if path == other.path, path.hasPrefix("~/"), let stateNumber, let now = other.stateNumber, stateNumber != now {
            return true
        }
        if let volume, let now = other.volume, volume != now { return false }
        if let number, let now = other.number { return number == now }
        return path == other.path
    }

    /// The container of the app on iOS. On the Mac vaults are anywhere and are restored on their own.
    static var appContainer: URL? {
        #if os(iOS)
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        #else
        nil
        #endif
    }

    private static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// The state in the storage describes another folder than the one that is open now.
struct SyncStateOfAnotherFolder: Error {}
