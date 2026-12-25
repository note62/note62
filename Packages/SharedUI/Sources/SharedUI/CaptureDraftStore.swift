import CryptoKit
import Foundation
import SyncKit
import VaultKit

// The text of the To Inbox and Task sheets on the device, for when the system ends the app (docs/09): files in the
// storage of the app, per vault, never in the vault. Every open sheet writes and removes only its own file, so that
// another capture never takes away a text that still waits. They have complete data protection and are left out of
// backups.

/// What is kept of an open sheet.
struct CaptureDraft: Codable, Equatable {
    var kind: QuickCaptureModel.TextKind
    var text: String
}

/// How the draft of a vault may be stored.
enum CaptureDraftSeal: Sendable {
    /// The vault is not encrypted: readable, protected by the device.
    case plain
    /// The vault has client-side encryption (ADR 0007): only encrypted with its key.
    case key(VaultKey)
    /// It has, and the key cannot be loaded: nothing is stored.
    case unavailable
}

public struct CaptureDraftStore: Sendable {
    private static let plainMark: UInt8 = 0
    private static let sealedMark: UInt8 = 1
    private static let label = Data("N62 capture draft v1".utf8)

    private static let name = "capture-draft"

    /// The files that open sheets write, by path. An entry ends with the sheet, or with its model.
    @MainActor private static var owners: [String: Owner] = [:]

    private struct Owner {
        weak var model: AnyObject?
    }

    private let directory: URL
    /// Where the draft lies when no other one does.
    let file: URL

    public init(applicationSupport: URL, vaultID: UUID) {
        directory = VaultSupportFolder.root(applicationSupport: applicationSupport, vaultID: vaultID)
        file = directory.appendingPathComponent(Self.name)
    }

    /// Every stored draft, ``file`` first.
    var files: [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0 == Self.name || $0.hasPrefix(Self.name + "-") }.sorted()
            .map { directory.appendingPathComponent($0) }
    }

    /// A file no draft is in and no sheet writes.
    @MainActor func freeFile() -> URL {
        if !FileManager.default.fileExists(atPath: file.path), !isOwned(file, byOtherThan: nil) { return file }
        return directory.appendingPathComponent(Self.name + "-" + UUID().uuidString)
    }

    @MainActor func isOwned(_ file: URL, byOtherThan model: AnyObject?) -> Bool {
        guard let owner = Self.owners[file.path]?.model else { return false }
        return owner !== model
    }

    @MainActor func claim(_ file: URL, for model: AnyObject) { Self.owners[file.path] = Owner(model: model) }
    @MainActor func release(_ file: URL) { Self.owners[file.path] = nil }

    /// Removes every draft of the vault.
    public func remove() {
        files.forEach(remove)
    }

    func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
    }

    func write(_ draft: CaptureDraft, seal: CaptureDraftSeal, to file: URL) {
        guard let json = try? JSONEncoder().encode(draft) else { return }
        var data: Data
        switch seal {
        case .plain:
            data = Data([Self.plainMark]) + json
        case .key(let key):
            guard let sealed = try? AES.GCM.seal(json, using: Self.draftKey(key), authenticating: Self.label),
                let combined = sealed.combined
            else { return }
            data = Data([Self.sealedMark]) + combined
        case .unavailable:
            // An encrypted draft of before stays; a readable one (the vault was not encrypted then) goes.
            files.filter(holdsPlainDraft).forEach(remove)
            return
        }
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: [.atomic, .completeFileProtection])) != nil else { return }
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Whether a draft is stored, readable now or not.
    var hasDraft: Bool { !files.isEmpty }

    /// Whether the draft in `file` is readable without a key (it was made before the vault was encrypted).
    func holdsPlainDraft(_ file: URL) -> Bool { (try? Data(contentsOf: file))?.first == Self.plainMark }

    /// The draft in `file`; `nil` when there is none or it cannot be opened now (it waits for its key).
    func read(_ file: URL, seal: CaptureDraftSeal) -> CaptureDraft? {
        guard let data = try? Data(contentsOf: file), let mark = data.first else { return nil }
        let body = data.dropFirst()
        let json: Data?
        switch (mark, seal) {
        case (Self.plainMark, _):
            json = Data(body)
        case (Self.sealedMark, .key(let key)):
            json = (try? AES.GCM.SealedBox(combined: body)).flatMap {
                try? AES.GCM.open($0, using: Self.draftKey(key), authenticating: Self.label)
            }
        default:
            json = nil
        }
        return json.flatMap { try? JSONDecoder().decode(CaptureDraft.self, from: $0) }
    }

    private static func draftKey(_ key: VaultKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key.exportedBytes()), info: label, outputByteCount: 32)
    }
}
