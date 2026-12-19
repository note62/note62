import Foundation
import Testing

@testable import SharedUI

@MainActor
private final class MemoryNoticeStore: GitSyncNoticeStore {
    var shown: Set<UUID> = []
    func wasShown(vault: UUID) -> Bool { shown.contains(vault) }
    func markShown(vault: UUID) { shown.insert(vault) }
}

/// Holds a background job until the test lets it go, and tells the test when the job has started.
private final class DetectGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var entered = false

    var hasEntered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return entered
    }

    /// Called on the background thread: reports it is in, then waits for `release()`.
    func enter() {
        lock.lock()
        entered = true
        lock.unlock()
        semaphore.wait()
    }

    func release() { semaphore.signal() }
}

@MainActor @Suite struct GitSyncNoticeTests {
    private let root = URL(fileURLWithPath: "/vault")

    private func notice(
        _ store: (any GitSyncNoticeStore)?, vault: UUID = UUID(), inRepository: Bool = true
    ) -> GitSyncNotice {
        GitSyncNotice(vault: vault, root: root, store: store, detect: { _ in inRepository })
    }

    @Test func appearsWhenSyncIsOnAndTheVaultIsInARepository() async {
        let notice = notice(MemoryNoticeStore())
        await notice.evaluate(syncEnabled: true)
        #expect(notice.isShown)
    }

    @Test func staysAwayWithoutSynchronization() async {
        let store = MemoryNoticeStore()
        let notice = notice(store)
        await notice.evaluate(syncEnabled: false)
        #expect(!notice.isShown)
        #expect(store.shown.isEmpty)
    }

    @Test func staysAwayOutsideARepository() async {
        let store = MemoryNoticeStore()
        let notice = notice(store, inRepository: false)
        await notice.evaluate(syncEnabled: true)
        #expect(!notice.isShown)
        #expect(store.shown.isEmpty)
    }

    @Test func staysAwayWithoutAStore() async {
        let notice = notice(nil)
        await notice.evaluate(syncEnabled: true)
        #expect(!notice.isShown)
    }

    @Test func comesOnlyOncePerVault() async {
        let store = MemoryNoticeStore()
        let vault = UUID()
        let first = notice(store, vault: vault)
        await first.evaluate(syncEnabled: true)
        first.dismiss()
        #expect(!first.isShown)
        await first.evaluate(syncEnabled: true)
        #expect(!first.isShown)
        // Another window, or the next start of the app: the store remembers.
        let again = notice(store, vault: vault)
        await again.evaluate(syncEnabled: true)
        #expect(!again.isShown)
        // Another vault has its own.
        let other = notice(store)
        await other.evaluate(syncEnabled: true)
        #expect(other.isShown)
    }

    @Test func switchingSynchronizationOnLaterShowsIt() async {
        let store = MemoryNoticeStore()
        let notice = notice(store)
        await notice.evaluate(syncEnabled: false)
        await notice.evaluate(syncEnabled: true)
        #expect(notice.isShown)
    }

    @Test func aCancelledCheckDoesNotUseUpTheNotice() async {
        let store = MemoryNoticeStore()
        // The look into the folders waits for the test to release it, so the cancellation always lands while the
        // look is running, however slow the machine is.
        let gate = DetectGate()
        let notice = GitSyncNotice(
            vault: UUID(), root: root, store: store,
            detect: { _ in
                gate.enter()
                return true
            })
        let task = Task { await notice.evaluate(syncEnabled: true) }
        while !gate.hasEntered { await Task.yield() }
        task.cancel()
        gate.release()
        await task.value
        #expect(!notice.isShown)
        #expect(store.shown.isEmpty)
        // The next check, not cancelled, shows it.
        let again = GitSyncNotice(vault: UUID(), root: root, store: store, detect: { _ in true })
        await again.evaluate(syncEnabled: true)
        #expect(again.isShown)
    }

    @Test func userDefaultsKeepTheFlagPerVault() {
        let suite = "git-notice-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsGitSyncNoticeStore(defaults: defaults)
        let vault = UUID()
        #expect(!store.wasShown(vault: vault))
        store.markShown(vault: vault)
        #expect(store.wasShown(vault: vault))
        #expect(!store.wasShown(vault: UUID()))
    }
}
