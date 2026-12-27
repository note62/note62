import Foundation

/// A tap on the box of a task in a widget (docs/10, ADR 0013): the widget leaves it in the mailbox and the app writes
/// the note. It always wants the task done, never "the other state", and names the line as the widget saw it.
public struct TaskCheck: MailboxRecord, Equatable {
    public var vaultID: UUID
    /// The note: its path in the vault and, where it has one, its stable ID.
    public var path: String
    public var note: String?
    /// The 0-based line of the task in the file and the line itself.
    public var line: Int
    public var source: String
    public var tapped: Date
    /// `yyyy-MM-dd` for the check of a habit, which has no line ([ADR 0013]); nil for a task.
    public var day: String?

    public init(
        vaultID: UUID, path: String, note: String?, line: Int, source: String, tapped: Date, day: String? = nil
    ) {
        self.vaultID = vaultID
        self.path = path
        self.note = note
        self.line = line
        self.source = source
        self.tapped = tapped
        self.day = day
    }

    public static var folderName: String { "TaskChecks" }
    public static var isReadableWhenLocked: Bool { true }
    public static func encoder() -> JSONEncoder { JSONEncoder() }
    public static func decoder() -> JSONDecoder { JSONDecoder() }
}

public typealias TaskCheckMailbox = RecordMailbox<TaskCheck>

extension WidgetSnapshot {
    /// The record of a tap on the task `id` as the widget showed it: of the vault `shown`, reading `source`. The app
    /// may have written a newer snapshot than the one on the screen; nil then, when the task reads otherwise, and
    /// when the snapshot has no such task or not enough of it.
    public func check(of id: String, vault shown: UUID, source: String, now: Date = Date()) -> TaskCheck? {
        guard shown == vaultID, !source.isEmpty,
            let item = items.first(where: { $0.id == id }), item.source == source
        else { return nil }
        return TaskCheck(
            vaultID: vaultID, path: item.path, note: item.note, line: item.line, source: item.source, tapped: now)
    }

    /// The tasks whose check waits for the app: the widget shows their box checked and not yet written.
    public func waiting(_ checks: [TaskCheck]) -> Set<String> {
        let waiting = items.filter { item in
            checks.contains {
                $0.day == nil && $0.vaultID == vaultID && $0.path == item.path && $0.note == item.note
                    && $0.line == item.line && $0.source == item.source
            }
        }
        return Set(waiting.map(\.id))
    }
}
