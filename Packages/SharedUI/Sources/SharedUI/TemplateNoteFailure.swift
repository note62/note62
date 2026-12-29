import Foundation

/// Why a note could not be made from a template.
public enum TemplateNoteFailure: Error, Sendable, Equatable {
    /// The template note (at this vault path) cannot be read.
    case unreadableTemplate(String)
    /// The note goes to a locked folder and the keys of the vault cannot be read.
    case keysUnavailable
    /// It is not known whether the note goes to a protected folder (``VaultSession/isProtectionUnclear``).
    case protectionUnclear
    /// The note cannot be written.
    case notWritten
    /// The template names a folder the caller does not write into.
    case folderNotAllowed

    public var message: String {
        switch self {
        case .unreadableTemplate(let path): String(localized: "“\(path)” cannot be read.")
        case .keysUnavailable: String(localized: "The keys of this vault cannot be read.")
        case .protectionUnclear: VaultSession.unclearProtectionMessage
        case .notWritten, .folderNotAllowed: String(localized: "The note cannot be written.")
        }
    }
}
