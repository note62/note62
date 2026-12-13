import Foundation

/// What the index of the open vault is doing.
public enum IndexState: Equatable, Sendable {
    case disabled
    /// Opening the database and comparing it with the files (the first run on a big vault takes a while).
    case building
    case ready
    case failed(String)
}
