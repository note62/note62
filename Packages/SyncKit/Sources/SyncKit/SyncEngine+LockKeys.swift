import Foundation

/// The password of the protected notes changed on two devices at the same time (`docs/16-zamcene-poznamky.md`): the
/// file on the server stands, and the user of this device has to hear that the change made here is gone.
extension SyncEngine {
    /// A key file changed here was replaced by the one on the server, in the last run or in an earlier one, and
    /// ``forgetReplacedLockKey()`` was not called since. It holds also when that run failed afterwards.
    public var lockKeyWasReplaced: Bool { state.lockKeyReplaced }

    /// The user was told.
    public func forgetReplacedLockKey() async throws {
        try await withConflictState { state.lockKeyReplaced = false }
    }

    /// Saved before the file is replaced: after a crash in between, both files are equal and nothing would tell any
    /// more that there was another one.
    func noteLockKeyReplaced() async throws {
        state.lockKeyReplaced = true
        try await storage.saveState(state)
    }
}
