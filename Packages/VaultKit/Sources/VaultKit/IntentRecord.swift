import Foundation

/// What a shortcut wanted to write while the device was locked and the vault could not be read (docs/10, "App
/// Intents"): the app writes it once the device is unlocked. It has to be made on a locked device, so unlike a shared
/// clip the file is readable after the first unlock.
public struct IntentRecord: MailboxRecord, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// `text` is a new note of the Inbox.
        case inbox
        /// `text` is the whole line of a task for the note with the tasks of the Inbox.
        case task
    }

    /// The file a run is about to write for the record.
    public struct PlannedFile: Codable, Equatable, Sendable {
        /// Its vault path.
        public var path: String
        /// SHA-256 of its bytes, which tells it from a file somebody else gave the same name.
        public var digest: String

        public init(path: String, digest: String) {
            self.path = path
            self.digest = digest
        }
    }

    public var vaultID: UUID
    public var kind: Kind
    public var text: String
    /// Stored before the write, so a run after one that ended right after it does not write the note again.
    public var planned: PlannedFile?

    public init(vaultID: UUID, kind: Kind, text: String) {
        self.vaultID = vaultID
        self.kind = kind
        self.text = text
    }

    public static var folderName: String { "IntentRecords" }
    public static var isReadableWhenLocked: Bool { true }
    public static func encoder() -> JSONEncoder { JSONEncoder() }
    public static func decoder() -> JSONDecoder { JSONDecoder() }
}

public typealias IntentRecordMailbox = RecordMailbox<IntentRecord>
