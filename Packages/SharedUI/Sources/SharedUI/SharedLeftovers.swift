import Foundation
import VaultKit

/// What the app and its extensions left in the shared container for a vault (docs/10).
public enum SharedLeftovers {
    /// Removes what names something of `vaults`, which cannot be used from this app any more: the folders the window of
    /// the Share extension offers. Of the vaults the app does not remember any more (`remembered` are the others) also
    /// the taps in the widgets that nobody will write; a vault that is only out of reach now may come back and gets
    /// them then. What the user shared is not of a vault and stays.
    public static func remove(of vaults: [UUID], remembered: [UUID], in container: URL) {
        SharePlaces.remove(ofVaults: vaults, in: container)
        let forgotten = Set(vaults).subtracting(remembered)
        guard !forgotten.isEmpty else { return }
        let checks = TaskCheckMailbox(
            directory: container.appending(path: TaskCheck.folderName, directoryHint: .isDirectory))
        for entry in checks.pending() {
            guard let check = try? checks.read(entry), forgotten.contains(check.vaultID) else { continue }
            try? checks.remove(entry)
        }
    }
}
