import Foundation
import VaultKit

/// Why a note cannot be shown.
public enum NoteFailure: Error, Equatable, Sendable {
    case notFound
    case notUTF8
    case symbolicLink
    /// The file is bigger than VaultKit reads (`VaultError.fileTooLarge`).
    case tooLarge
    /// The file is not on this device (iCloud Drive or another provider) and is being downloaded.
    case notDownloaded
    case other(String)

    init(_ error: Error) {
        switch error as? VaultError {
        case .notFound?: self = .notFound
        case .notUTF8?: self = .notUTF8
        case .symbolicLink?: self = .symbolicLink
        case .fileTooLarge?: self = .tooLarge
        case .notDownloaded?: self = .notDownloaded
        default: self = .other((error as NSError).localizedDescription)
        }
    }

    /// The system description of the failure (the app shows its own localized text for the known cases).
    var message: String {
        switch self {
        case .other(let message): message
        default: String(describing: self)
        }
    }
}
