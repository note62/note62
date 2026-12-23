import Foundation

/// The sizes of the text of a note, as the Information of it shows them.
public struct TextCounts: Equatable, Sendable {
    public var words = 0
    public var characters = 0
    public var lines = 0

    public init() {}

    public init(of text: String) {
        words = text.split(whereSeparator: \.isWhitespace).count
        characters = text.count
        lines = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
    }
}

/// The encryption state of the Information of a note.
public enum NoteEncryption: Equatable, Sendable {
    case notEncrypted
    case encrypted
    case unlocked

    public init(isEncrypted: Bool, isUnlocked: Bool) {
        self = isEncrypted ? (isUnlocked ? .unlocked : .encrypted) : .notEncrypted
    }
}

extension VaultSession {
    public func encryption(of info: NoteInfo) -> NoteEncryption {
        NoteEncryption(isEncrypted: info.isEncrypted, isUnlocked: locks.state == .unlocked)
    }
}
