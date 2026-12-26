import Foundation
import Observation

/// When the bar with the way back (after a rename, a move or a move to the trash) is on screen (docs/09, Vrácení).
/// It says nothing about the undo itself, which stays when the bar goes.
@MainActor
@Observable
final class UndoBarVisibility {
    /// How long the bar stays.
    static let duration = Duration.seconds(8)

    private(set) var isShown = false
    /// What keeps the bar on screen right now; the time starts again when the last of them goes.
    @ObservationIgnored private(set) var holds: Set<UndoBarHold> = []
    @ObservationIgnored private(set) var timer: Task<Void, Never>?
    /// The wait of the time; tests end it themselves.
    @ObservationIgnored var wait: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Called when the bar goes, however it goes.
    @ObservationIgnored var didHide: (@MainActor () -> Void)?

    /// A new change: the bar comes (or stays) with a new time.
    func show() {
        // A bar that is on screen keeps its holds: its views do not report an unchanged pointer or focus again, and
        // one that leaves releases its hold itself.
        if !isShown { holds = [] }
        isShown = true
        restart()
    }

    func hide() {
        guard isShown else { return }
        timer?.cancel()
        timer = nil
        holds = []
        isShown = false
        didHide?()
    }

    func hold(_ hold: UndoBarHold, _ isHolding: Bool) {
        guard isShown else { return }
        if isHolding {
            holds.insert(hold)
        } else if holds.remove(hold) == nil {
            return
        }
        restart()
    }

    private func restart() {
        timer?.cancel()
        timer = nil
        guard holds.isEmpty else { return }
        let wait = wait
        timer = Task { [weak self] in
            do { try await wait(Self.duration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }
}

/// What keeps the bar of the undo on screen.
public enum UndoBarHold: Hashable, Sendable {
    /// The pointer is over it.
    case pointer
    /// VoiceOver is on one of its parts.
    case voiceOver(Int)
}

extension VaultSession {
    /// The person opened another note. The bar of the undo belongs to what was on screen before (#1387).
    func countNewlyOpened() {
        noteOpenCount += 1
        items.undoBar.hide()
    }

    /// A rename or a move can be taken back: it replaces the offer of the trash and its bar comes.
    func offerUndoOfRefactor() {
        dismissLastTrashed()
        items.undoBar.didHide = nil
        items.undoBar.show()
    }

    /// Whether the bar that offers to take back a move to the trash is on screen.
    public var showsTrashBar: Bool { latestUndo == .trash && items.undoBar.isShown }

    /// Whether the bar that offers to take back a rename or a move is on screen.
    public var showsRefactorBar: Bool { latestUndo == .refactor && items.undoBar.isShown }

    /// The pointer or VoiceOver came to the bar or left it.
    public func holdUndoBar(_ hold: UndoBarHold, _ isHolding: Bool) {
        items.undoBar.hold(hold, isHolding)
    }
}
