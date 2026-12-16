import Foundation
import SyncKit

/// Why a repair of the server was not done, in terms the views can explain. Nothing on the server was changed.
public enum ListingRepairProblem: Error, Equatable, Sendable {
    /// The name is not on the list any more (the listing changed), or it is not a kind that can be repaired.
    case notRepairable
    /// The vault has no file that could take the place of the remote one: it may be the only copy of the note.
    case noLocalFile
    /// The synchronization is off, so the server is not looked at.
    case synchronizationOff
    /// The server or the adapter refused; the text is the technical detail, never a secret.
    case failed(String)
}

extension SyncService {
    /// Names on the server that can be replaced with the local version (``replaceRemoteVersion(named:)``).
    public func canReplaceRemoteVersion(named name: String) -> Bool {
        account.isEnabled && !account.isEncrypted
            && listingIssues.contains { $0.kind == .nameNotNFC && $0.name == name }
    }

    /// "Overwrite the damaged remote version with the local one" for a name that the server stores in another Unicode
    /// form (so it is never synchronized): the object under that name is deleted from the server and the file of the
    /// vault goes there on the next run. Needs a local file of that name; otherwise nothing is deleted
    /// (``ListingRepairProblem/noLocalFile``). Only the user asks for it.
    public func replaceRemoteVersion(named name: String) async throws {
        guard account.isEnabled else { throw ListingRepairProblem.synchronizationOff }
        guard let issue = listingIssues.first(where: { $0.kind == .nameNotNFC && $0.name == name }),
            !account.isEncrypted
        else { throw ListingRepairProblem.notRepairable }
        do {
            try await withConflictEngine { engine in try await engine.replaceRemoteName(issue) }
        } catch SyncError.cannotReplaceRemoteName {
            throw ListingRepairProblem.noLocalFile
        } catch let error as SyncAdapterError {
            throw ListingRepairProblem.failed(SyncFailure(error).detail)
        } catch SyncSetupError.missingCredentials {
            throw ListingRepairProblem.synchronizationOff
        } catch {
            throw ListingRepairProblem.failed((error as NSError).localizedDescription)
        }
        listingIssues.removeAll { $0.kind == issue.kind && $0.name == issue.name }
        await syncNow()
    }
}
