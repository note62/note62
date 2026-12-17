import Foundation
import VaultKit

/// An image the person attached to a message (pasted from the clipboard). It goes to an ACP agent as a content block
/// `image` (base64 and `mimeType`), and only when the agent announced `promptCapabilities.image` (docs/08, "Obrázky ve
/// zprávě"). The bytes are already in a format the protocol names and within the limits below: the conversion and the
/// downscaling are made by whoever creates the value (`SharedUI`, `AgentImageIntake`).
public struct AgentImage: Sendable, Equatable, Identifiable {
    public let id: UUID
    /// The name shown on the chip; never leaves the device (the prompt carries only the bytes and the type).
    public var name: String
    public var mimeType: String
    public var data: Data
    /// The file the image was read from, when it was a file. It never leaves the device: the access rules are asked
    /// again about it before every send (a folder excluded after the paste must stop the image).
    public var source: URL?

    public init(id: UUID = UUID(), name: String, mimeType: String, data: Data, source: URL? = nil) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.data = data
        self.source = source
    }

    /// The most bytes of one image after conversion. Four of them in base64 stay far under the 16 MiB a message of
    /// the remote connection may have.
    public static let maxBytes = 2 * 1_048_576
    /// The most images in one message.
    public static let maxCount = 4
    /// The formats that go to the agent as they are.
    public static let supportedMimeTypes = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// The type of the image by its first bytes (never by the name): `nil` for anything the protocol does not name.
    public static func mimeType(of data: Data) -> String? {
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if head.starts(with: Array("GIF87a".utf8)) || head.starts(with: Array("GIF89a".utf8)) { return "image/gif" }
        if head.count >= 12, head.starts(with: Array("RIFF".utf8)), Array(head[8..<12]) == Array("WEBP".utf8) {
            return "image/webp"
        }
        return nil
    }

    /// A chip that names a protected (locked) file: such an image is never sent.
    var isLocked: Bool { AgentNoteAccess.isLocked(name) }
}

extension AgentNoteAccess {
    /// Whether an image file may be sent to the agent: not a locked file (`.n62lock`), and a file inside the vault is
    /// not hidden from agents (ignored, excluded folder) and has no locked twin (the plaintext next to a locked
    /// file is not served). A file outside the vault is the person's own choice, so only the name is checked.
    public func canSendImageFile(at url: URL) -> Bool {
        if Self.isLocked(url.lastPathComponent) { return false }
        let root = vault.rootURL.standardizedFileURL.resolvingSymlinksInPath().path
        let file = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard file.hasPrefix(root + "/") else { return true }
        let relative = String(file.dropFirst(root.count + 1))
        // The plaintext file has to be there and carry no locked payload now: a file overwritten in place with the locked
        // format after it was attached must not be sent from the bytes read before.
        return !isHidden(relative) && isPlainNote(relative)
    }
}
