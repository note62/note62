import Foundation

/// Calls `tick` at the start of every minute while it returns true. The editor redraws its date chips with it, so a
/// date with a time turns overdue when the time comes, without any edit.
@MainActor
final class MinuteTicker {
    private var task: Task<Void, Never>?

    init(tick: @escaping @MainActor () -> Bool) {
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.secondsToNextMinute()))
                guard !Task.isCancelled, tick() else { break }
            }
            self?.task = nil
        }
    }

    deinit { task?.cancel() }

    /// A little after the minute starts, so the clock has certainly reached it.
    nonisolated static func secondsToNextMinute(now: Date = Date()) -> Double {
        let seconds = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
        return 60 - seconds + 0.2
    }
}
