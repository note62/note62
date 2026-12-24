import Foundation
import Observation

/// Why the name typed in the "New Vault" dialog cannot be used.
public enum NewVaultNameIssue: Equatable, Sendable {
    case empty
    /// Contains `/`, `:` or a control character.
    case invalidCharacter
    /// Starts with a dot (a hidden folder, `.` and `..`).
    case leadingDot
    case tooLong

    /// The longest folder name the file systems of the Mac take, in UTF-8 bytes.
    public static let maxBytes = 255

    /// `nil` when the name is usable. Leading and trailing white space is ignored (see ``NewVaultModel/trimmedName``).
    public static func check(_ name: String) -> NewVaultNameIssue? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        let forbidden = trimmed.unicodeScalars.contains {
            $0 == "/" || $0 == ":" || $0.properties.generalCategory == .control
        }
        if forbidden { return .invalidCharacter }
        if trimmed.hasPrefix(".") { return .leadingDot }
        if trimmed.utf8.count > maxBytes { return .tooLong }
        return nil
    }

    /// The reason in the language of the app.
    public var message: String {
        switch self {
        case .empty: String(localized: "Enter a name for the vault.")
        case .invalidCharacter: String(localized: "The name cannot contain “/” or “:”.")
        case .leadingDot: String(localized: "The name cannot start with a dot.")
        case .tooLong: String(localized: "The name is too long.")
        }
    }
}

/// What the file system has at a path. The dialog asks through this, so tests do not need a disk.
public struct NewVaultFileSystem: Sendable {
    public enum Kind: Equatable, Sendable {
        case missing
        case folder
        /// A file, a link to a file or anything else that is not a folder.
        case other
    }

    public var kind: @Sendable (URL) -> Kind
    public var createFolder: @Sendable (URL) throws -> Void

    public init(kind: @escaping @Sendable (URL) -> Kind, createFolder: @escaping @Sendable (URL) throws -> Void) {
        self.kind = kind
        self.createFolder = createFolder
    }

    public static let live = NewVaultFileSystem(
        kind: { url in
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return .missing }
            return isFolder.boolValue ? .folder : .other
        },
        // Never `withIntermediateDirectories`: the location exists and the folder must not exist yet.
        createFolder: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false) })
}

/// What the app does after the dialog is confirmed.
public struct NewVaultRequest: Equatable, Sendable {
    public var folder: URL
    /// The folder was created just now (so it is empty); `false` for a folder that already existed.
    public var isNew: Bool
    /// Only for a new folder: an existing one is opened as it is.
    public var createsPara: Bool
}

/// What came of an attempt to make the folder of a new vault.
enum NewVaultOutcome: Equatable, Sendable {
    case created
    /// A folder of that name is there; nothing was changed.
    case exists
    case failed(String)
}

/// State and decisions of the "New Vault" dialog. Nothing is deleted or overwritten: a name that is taken by a folder
/// asks whether to open it, a name taken by a file is an error.
@MainActor
@Observable
public final class NewVaultModel {
    public var name = "" {
        didSet { if name != oldValue { existing = nil; failure = nil } }
    }
    public var location: URL? {
        didSet { if location != oldValue { existing = nil; failure = nil } }
    }
    public var createsPara = false
    /// The folder the name points to when it exists already; the dialog asks what to do about it.
    public private(set) var existing: URL?
    /// Why the last attempt failed (a file of that name, or the folder could not be created).
    public private(set) var failure: String?

    /// The folder is being made off the main thread.
    public internal(set) var isSubmitting = false

    @ObservationIgnored let fileSystem: NewVaultFileSystem

    public init(location: URL? = nil, fileSystem: NewVaultFileSystem = .live) {
        self.location = location
        self.fileSystem = fileSystem
    }

    public var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The reason the name is not usable, shown once the user typed something.
    public var nameIssue: NewVaultNameIssue? { NewVaultNameIssue.check(name) }

    /// The text under the name field: nothing for an untouched field.
    public var hint: String? {
        guard !name.isEmpty else { return nil }
        return nameIssue?.message
    }

    public var canCreate: Bool { nameIssue == nil && location != nil && existing == nil }

    /// Creates the folder, or - when it exists - sets ``existing`` for the user to decide. Returns what to open.
    public func submit() -> NewVaultRequest? {
        guard canCreate, let location else { return nil }
        let target = location.appendingPathComponent(trimmedName, isDirectory: true)
        guard apply(Self.create(target, in: fileSystem), to: target) else { return nil }
        return NewVaultRequest(folder: target, isNew: true, createsPara: createsPara)
    }

    /// The decision about the folder of a new vault. It only ever makes a folder that is not there.
    nonisolated static func create(_ target: URL, in fileSystem: NewVaultFileSystem) -> NewVaultOutcome {
        switch fileSystem.kind(target) {
        case .missing:
            do {
                try fileSystem.createFolder(target)
                return .created
            } catch {
                // A provider may have brought the folder in meanwhile.
                if fileSystem.kind(target) == .folder { return .exists }
                return .failed((error as NSError).localizedDescription)
            }
        case .folder:
            return .exists
        case .other:
            return .failed(String(localized: "A file with this name already exists in this location."))
        }
    }

    /// Puts `outcome` into the state of the dialog; `true` when there is a new vault to open.
    func apply(_ outcome: NewVaultOutcome, to target: URL) -> Bool {
        switch outcome {
        case .created:
            return true
        case .exists:
            existing = target
        case .failed(let message):
            failure = message
        }
        return false
    }

    /// "Open as Vault": the existing folder is opened as it is.
    public func openExisting() -> NewVaultRequest? {
        guard let existing else { return nil }
        return NewVaultRequest(folder: existing, isNew: false, createsPara: false)
    }

    /// "Choose Another Name": back to the form.
    public func chooseAnotherName() {
        existing = nil
    }
}
