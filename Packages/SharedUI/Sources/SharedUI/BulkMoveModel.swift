import Foundation
import Observation
import VaultKit

/// The model of the dialog that moves the selected items into a folder the user chooses (docs/09, "Soubory"). The
/// move itself is `VaultSession.moveItems(_:into:)`.
@MainActor
@Observable
public final class BulkMoveModel: Identifiable {
    public enum Phase: Equatable {
        /// The user chooses the folder.
        case input
        case applying
        /// The move is over; `failures` of the outcome say what did not go.
        case done(BulkOutcome)
    }

    public let id = UUID()
    /// The items to move: no item lies inside another.
    public let paths: [String]
    /// The folder of the move (`""` is the vault itself).
    public var destinationFolder: String
    public private(set) var phase: Phase = .input
    @ObservationIgnored private weak var session: VaultSession?

    init(session: VaultSession, paths: [String]) {
        self.session = session
        self.paths = paths
        let parents = Set(paths.map { VaultPath.normalized(VaultPath.parent(of: $0)) })
        destinationFolder = parents.count == 1 ? (paths.first.map { VaultPath.parent(of: $0) } ?? "") : ""
    }

    /// The folders that can be chosen: none of them lies inside an item that moves.
    public var folders: [String] { session?.folders(forMovingAway: paths) ?? [] }

    /// At least one item is not in the chosen folder already.
    public var canSubmit: Bool {
        guard phase == .input else { return false }
        let folder = VaultPath.normalized(destinationFolder)
        return paths.contains { VaultPath.normalized(VaultPath.parent(of: $0)) != folder }
    }

    public func submit() async {
        guard let session, canSubmit else { return }
        phase = .applying
        phase = .done(await session.moveItems(paths, into: destinationFolder))
    }
}
