import Foundation
import ViewsKit

/// Lets one view edit at a time read, change and write a note. `Vault.writeNote` replaces a file atomically, but
/// the read before it is not part of that, so two overlapping edits of the same note (two cells typed quickly, a
/// card and a task moved) would both start from the original text and the second write would drop the first.
/// One lock for all edits is enough: an edit is one small file.
enum ViewEditGate {
    private static let lock = NSLock()

    static func perform<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

/// The value a table cell had when the user started to edit it. The write is checked against that value, not
/// against what the index shows by the time the edit is committed: when the note changed on disk meanwhile, the
/// edit is refused instead of silently replacing the other change.
public struct CellEditBaseline {
    public private(set) var captured: (row: TableRow, value: ViewValue)?

    public init() {}

    /// Remembers the row and value the edit starts from; the first call of an edit wins.
    public mutating func begin(row: TableRow, value: ViewValue) {
        if captured == nil { captured = (row, value) }
    }

    /// What the write is checked against: the captured state, or the current one when no edit has started.
    public func expectation(
        currentRow row: TableRow, currentValue value: ViewValue
    ) -> (row: TableRow, value: ViewValue) {
        captured ?? (row, value)
    }

    /// The edit is finished (committed or abandoned).
    public mutating func end() { captured = nil }
}

/// The results the views showed when a drag started, by token (the token travels in the dragged item; a drop on a
/// view of another window of the same vault finds the snapshot here). Only the newest few are kept.
@MainActor
final class ViewDragSnapshots {
    static let shared = ViewDragSnapshots()
    private var snapshots: [(token: UUID, result: ViewResult?)] = []

    func register(_ result: ViewResult?) -> UUID {
        let token = UUID()
        snapshots.append((token, result))
        if snapshots.count > 32 { snapshots.removeFirst(snapshots.count - 32) }
        return token
    }

    func result(_ token: UUID) -> ViewResult? {
        snapshots.first { $0.token == token }?.result
    }
}
