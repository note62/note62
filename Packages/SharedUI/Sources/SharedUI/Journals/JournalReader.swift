import CoreGraphics
import Foundation
import ImageIO
import LockKit
import VaultKit

/// Reads entries and their pictures for the timeline (ADR 0015), off the main thread and into memory only. It holds no
/// key: the keys and the gate of the journals are asked at the time of every read, before the file is decrypted and
/// once more when it is, so a journal that closes meanwhile gives nothing.
struct JournalReader: Sendable {
    enum Content<Value: Sendable>: Sendable {
        case content(Value)
        /// The notes are locked, or the journal is closed.
        case locked
        case failed
    }

    /// The longest text of an entry that is read for a card.
    static let maxTextBytes = 1024 * 1024

    let vault: Vault
    let keys: LockSessionHolder

    /// Whether the content of `path` may be shown now. Of a protected journal nothing is shown while it is closed, also
    /// not a file that is still readable on the disk (it came from another app and is not encrypted yet).
    func canRead(_ path: String) -> Bool { !readable([path]).isEmpty }

    /// Those of `paths` whose content may be shown now; the marks of the journals are read once for all of them.
    func readable(_ paths: [String]) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let journals = vault.protectedJournals().map { (path: JournalGate.comparable($0), isOpen: isOpen($0)) }
        let hasKey = keys.current != nil
        return Set(
            paths.filter { path in
                let compared = JournalGate.comparable(path)
                let around = journals.filter { JournalGate.isWithin(compared, $0.path) }
                if around.isEmpty, !Self.isEncrypted(path) { return true }
                return hasKey && around.allSatisfy(\.isOpen)
            })
    }

    private func isOpen(_ journal: String) -> Bool { vault.journalGate.isOpen(journal) }

    func text(of path: String) -> Content<String> {
        guarded(path) { key in
            guard let key else { return try? vault.readNote(at: path, maxBytes: Self.maxTextBytes) }
            let read = AttachmentProtection.lockedText(vault, path, session: key, maxBytes: Self.maxTextBytes)
            guard case .text(let text) = read else { return nil }
            return text
        }
    }

    /// The bytes of a small file as they are stored, and the content in them.
    func bytes(of path: String, maxBytes: Int) -> Content<(stored: Data, plain: Data)> {
        guarded(path) { key in
            let limit = key == nil ? maxBytes : LockedFile.maximumContainerSize(forPlainSize: maxBytes)
            guard let url = AttachmentProtection.regularFile(vault, path),
                let size = AttachmentProtection.size(of: path, in: vault), size <= limit,
                let stored = try? Data(contentsOf: url)
            else { return nil }
            guard let key else { return (stored, stored) }
            return (try? key.decrypt(stored)).map { (stored, $0) }
        }
    }

    /// The picture scaled down so that its longer side has at most `maxPixels`.
    func picture(at path: String, maxPixels: Int) -> Content<CGImage> {
        guarded(path) { key in
            let data: Data?
            if let key {
                data = AttachmentProtection.decrypted(vault: vault, path: path, session: key)
            } else {
                data = smallFile(path)
            }
            return data.flatMap { Self.scaled($0, maxPixels: maxPixels) }
        }
    }

    /// `read` gets the key for an encrypted file and `nil` for a readable one.
    private func guarded<Value>(_ path: String, _ read: (LockSession?) -> Value?) -> Content<Value> {
        guard canRead(path) else { return .locked }
        var key: LockSession?
        if Self.isEncrypted(path) {
            key = keys.current
            guard key != nil else { return .locked }
        }
        let value = read(key)
        guard canRead(path) else { return .locked }
        return value.map { .content($0) } ?? .failed
    }

    private static func isEncrypted(_ path: String) -> Bool {
        let name = VaultPath.name(of: path)
        return LockedNoteName.isLocked(name) || LockedAttachment.isProtected(name)
    }

    /// A readable picture has the limit of the protected ones.
    private func smallFile(_ path: String) -> Data? {
        guard let url = AttachmentProtection.regularFile(vault, path),
            let size = AttachmentProtection.size(of: path, in: vault), size <= LockedAttachment.maximumPlainSize
        else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func scaled(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
