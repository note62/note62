import CryptoKit
import Foundation
import SyncKit
import VaultKit

// The text of the To Inbox and Task sheets on the device, for when the system ends the app (docs/09): one file per
// vault in the storage of the app, never in the vault. It has complete data protection and is left out of backups.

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

    let file: URL

    public init(applicationSupport: URL, vaultID: UUID) {
        file = VaultSupportFolder.root(applicationSupport: applicationSupport, vaultID: vaultID)
            .appendingPathComponent("capture-draft")
    }

    public func remove() {
        try? FileManager.default.removeItem(at: file)
    }

    func write(_ draft: CaptureDraft, seal: CaptureDraftSeal) {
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
            if holdsPlainDraft { remove() }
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
    var hasDraft: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// Whether the stored draft is readable without a key (it was made before the vault was encrypted).
    var holdsPlainDraft: Bool { (try? Data(contentsOf: file))?.first == Self.plainMark }

    /// The stored draft; `nil` when there is none or it cannot be opened now (it waits for its key).
    func read(seal: CaptureDraftSeal) -> CaptureDraft? {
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
