import Foundation

/// Limits how many files are sealed or opened at once: each one is in memory twice (readable and encrypted), and
/// whoever holds a token could otherwise ask for a big file many times at the same moment. A request that finds no
/// free place waits a little for one (the others are usually quick) and is refused only after that.
final class CryptoGate: @unchecked Sendable {
    static let limit = 4
    /// How long a request waits for a place, in seconds.
    static let patience: TimeInterval = 5

    private struct Waiter {
        var id: Int
        var continuation: CheckedContinuation<Bool, Never>
        var timer: Task<Void, Never>?
    }

    private let lock = NSLock()
    private var running = 0
    private var waiters: [Waiter] = []
    private var nextID = 0
    private let sleep: @Sendable (TimeInterval) async -> Void
    let places: Int

    init(
        places: Int = CryptoGate.limit,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.places = places
        self.sleep = sleep
    }

    /// A place that gives itself back: when the ticket is let go (also unused, with the response that would have
    /// held it never started because the client went away) the place is free again. `nil` when none came free.
    func acquire(patience: TimeInterval = CryptoGate.patience) async -> GateTicket? {
        await enter(patience: patience) ? GateTicket(gate: self) : nil
    }

    /// True when there is a place (at once or after a wait); the caller must `leave()` after. False when none came
    /// free in ``patience`` seconds.
    func enter(patience: TimeInterval = CryptoGate.patience) async -> Bool {
        let id: Int? = lock.withLock {
            if running < places {
                running += 1
                return nil
            }
            nextID += 1
            return nextID
        }
        guard let id else { return true }
        return await withCheckedContinuation { continuation in
            let sleep = sleep
            let timer = Task { [weak self] in
                await sleep(patience)
                self?.expire(id)
            }
            let resumeNow: Bool = lock.withLock {
                // A place may have come free between the check and here.
                if running < places {
                    running += 1
                    return true
                }
                waiters.append(Waiter(id: id, continuation: continuation, timer: timer))
                return false
            }
            if resumeNow {
                timer.cancel()
                continuation.resume(returning: true)
            }
        }
    }

    func leave() {
        let next: Waiter? = lock.withLock {
            guard !waiters.isEmpty else {
                running -= 1
                return nil
            }
            // The place goes to the one that waited longest.
            return waiters.removeFirst()
        }
        next?.timer?.cancel()
        next?.continuation.resume(returning: true)
    }

    private func expire(_ id: Int) {
        let gone: Waiter? = lock.withLock {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
            return waiters.remove(at: index)
        }
        gone?.continuation.resume(returning: false)
    }
}

/// At most `limit` replacements of the header in a minute (0: no limit): each one costs a write with a lock and an
/// fsync, and a token holder could otherwise make the server do nothing else.
final class HeaderRateLimit: @unchecked Sendable {
    private let lock = NSLock()
    private var moments: [Date] = []
    private let limit: Int
    private let now: @Sendable () -> Date

    init(perMinute: Int, now: @escaping @Sendable () -> Date = { Date() }) {
        limit = perMinute
        self.now = now
    }

    /// Counts one replacement and says whether it may go on.
    func allow() -> Bool {
        guard limit > 0 else { return true }
        return lock.withLock {
            let moment = now()
            moments.removeAll { moment.timeIntervalSince($0) >= 60 }
            guard moments.count < limit else { return false }
            moments.append(moment)
            return true
        }
    }
}

/// A place of a ``CryptoGate``. Whoever holds it keeps the place; `release()` (once) or the end of its life (`deinit`)
/// gives it back, whichever comes first, so a place cannot get lost.
final class GateTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var gate: CryptoGate?

    fileprivate init(gate: CryptoGate) { self.gate = gate }

    func release() {
        let held: CryptoGate? = lock.withLock {
            defer { gate = nil }
            return gate
        }
        held?.leave()
    }

    deinit { release() }
}

/// The folders of the probe of the client are few and short-lived: older ones are removed when a new one comes, and
/// no more than ``limit`` exist at once, so a client that makes folders without end cannot fill the disk.
struct ProbeJanitor: Sendable {
    static let limit = 16
    static let maximumAge: TimeInterval = 10 * 60

    let directory: URL
    var now: @Sendable () -> Date = { Date() }

    /// May the folder `name` be used: it exists already, or there is a place for one more after the old ones went.
    func admit(_ name: String) -> Bool {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []
        var fresh: [String] = []
        for entry in names {
            let url = directory.appendingPathComponent(entry)
            let modified = (try? manager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            if let modified, now().timeIntervalSince(modified) > Self.maximumAge {
                try? manager.removeItem(at: url)
            } else {
                fresh.append(entry)
            }
        }
        return fresh.contains(name) || fresh.count < Self.limit
    }
}
