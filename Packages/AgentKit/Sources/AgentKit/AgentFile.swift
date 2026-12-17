import Foundation
import VaultKit

/// What a file attached to a message is for the agent (docs/08, "Přílohy ve zprávě").
public enum AgentAttachmentKind: String, Sendable, Codable, Equatable {
    case image
    case pdf
    /// A file of text (UTF-8): notes, code, tables as CSV, ...
    case text
    /// Anything else (a spreadsheet, an archive, ...): only an ACP agent can take it.
    case other
}

/// What is kept about an attachment after the message went: the name, the type and the size, never the content. The
/// history of conversations holds this and nothing else (an attachment restored from it is "unavailable").
public struct AgentAttachmentInfo: Sendable, Codable, Equatable {
    public var name: String
    public var kind: AgentAttachmentKind
    public var mimeType: String
    public var byteCount: Int

    public init(name: String, kind: AgentAttachmentKind, mimeType: String, byteCount: Int) {
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.byteCount = byteCount
    }
}

/// A file of any type the person attached to a message (pasted from the clipboard, dropped or chosen). Images that
/// are converted for the protocol are `AgentImage`s; this is everything else: a PDF, a text file, other files. It goes
/// to the agent according to what the agent can take (`AgentSession` for the direct API, `ACPClient.promptBlocks` for
/// ACP agents).
public struct AgentFile: Sendable, Equatable, Identifiable {
    public let id: UUID
    /// The name shown on the chip and given to the agent with the content; never a path.
    public var name: String
    public var mimeType: String
    public var data: Data
    /// The file it was read from, when it was a file. It never leaves the device as a path (only a file inside the
    /// vault is linked, by its path in the vault); the access rules are asked about it again before every send.
    public var source: URL?

    public init(id: UUID = UUID(), name: String, mimeType: String, data: Data, source: URL? = nil) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.data = data
        self.source = source
    }

    /// A file of the type `AgentFile.kind(name:data:)` finds out.
    public init(id: UUID = UUID(), name: String, data: Data, source: URL? = nil) {
        self.init(
            id: id, name: name, mimeType: Self.classify(name: name, data: data).mimeType, data: data, source: source)
    }

    public static let maxCount = 4
    /// The most bytes of one file.
    public static let maxBytes = 4 * 1_048_576
    /// The most bytes of a text file; a larger one is not read as text.
    public static let maxTextBytes = 1_048_576
    /// The most bytes of all the attachments (images and files) of one message. The base64 of them stays under the
    /// 16 MiB a message of the remote connection may have.
    public static let maxTotalBytes = 10 * 1_048_576

    public var kind: AgentAttachmentKind {
        if AgentImage.supportedMimeTypes.contains(mimeType) { return .image }
        if mimeType == "application/pdf" { return .pdf }
        if mimeType.hasPrefix("text/") || mimeType == "application/json" || mimeType == "application/xml" {
            return .text
        }
        return .other
    }

    public var info: AgentAttachmentInfo {
        AgentAttachmentInfo(name: name, kind: kind, mimeType: mimeType, byteCount: data.count)
    }

    /// A chip that names a protected (locked) file: such a file is never sent.
    var isLocked: Bool { AgentNoteAccess.isLocked(name) }

    /// The text of a text file (bytes that are not UTF-8 are read as Latin-1).
    var text: String { String(bytes: data, encoding: .utf8) ?? String(bytes: data, encoding: .isoLatin1) ?? "" }

    /// The type of a file by its content first and its name second (never by the name alone for what has a
    /// signature): a PDF by its header, text when the bytes are UTF-8 without a NUL, otherwise by the extension.
    public static func classify(name: String, data: Data) -> (kind: AgentAttachmentKind, mimeType: String) {
        if let image = AgentImage.mimeType(of: data) { return (.image, image) }
        if data.starts(with: Array("%PDF-".utf8)) { return (.pdf, "application/pdf") }
        let ext = (name as NSString).pathExtension.lowercased()
        let isText = !data.prefix(8_192).contains(0) && String(data: data, encoding: .utf8) != nil
        if isText || textExtensions[ext] != nil {
            return (.text, textExtensions[ext] ?? "text/plain")
        }
        return (.other, otherTypes[ext] ?? "application/octet-stream")
    }

    private static let textExtensions: [String: String] = [
        "md": "text/markdown", "markdown": "text/markdown", "txt": "text/plain", "csv": "text/csv",
        "tsv": "text/tab-separated-values", "html": "text/html", "css": "text/css", "json": "application/json",
        "xml": "application/xml", "yaml": "text/plain", "yml": "text/plain", "swift": "text/plain",
        "py": "text/plain", "js": "text/plain", "ts": "text/plain", "sh": "text/plain", "log": "text/plain",
    ]
    private static let otherTypes: [String: String] = [
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "zip": "application/zip",
    ]
}

/// Why the attachments of a message cannot go (the panel words it in the language of the app).
public enum AgentAttachmentProblem: Error, Equatable, Sendable {
    /// More images and files than `AgentImage.maxCount` and `AgentFile.maxCount` allow.
    case tooMany
    /// One file is over its limit (`AgentFile.maxBytes`, or `maxTextBytes` for text).
    case tooLarge(name: String)
    /// All the attachments together are over `AgentFile.maxTotalBytes`.
    case totalTooLarge
    /// A protected (locked) file or one hidden from agents.
    case locked(name: String)
    /// The agent (the direct API of the provider) takes no images.
    case imagesUnsupported
    /// The agent (the direct API of the provider) takes no PDF.
    case pdfUnsupported(name: String)
    /// A file of a type the direct API cannot take.
    case typeUnsupported(name: String)

    public var description: String {
        switch self {
        case .tooMany: "A message can hold up to \(AgentImage.maxCount) images and \(AgentFile.maxCount) files."
        case .tooLarge(let name): "The file \(name) is too large to attach."
        case .totalTooLarge: "The attachments are too large together."
        case .locked(let name): "The file \(name) is protected or hidden from agents and is never sent."
        case .imagesUnsupported: "This model does not take images."
        case .pdfUnsupported(let name): "This model does not take PDF files (\(name))."
        case .typeUnsupported(let name):
            "The file \(name) is of a type this model cannot take. Text files, images and PDF files can be attached."
        }
    }

    /// The limits that hold for any agent: the number and the sizes. Nothing is checked about what the agent takes.
    public static func check(images: [AgentImage], files: [AgentFile]) -> AgentAttachmentProblem? {
        if images.count > AgentImage.maxCount || files.count > AgentFile.maxCount { return .tooMany }
        if let large = images.first(where: { $0.data.count > AgentImage.maxBytes }) {
            return .tooLarge(name: large.name)
        }
        for file in files {
            let limit = file.kind == .text ? AgentFile.maxTextBytes : AgentFile.maxBytes
            if file.data.count > limit { return .tooLarge(name: file.name) }
        }
        let total = images.reduce(0) { $0 + $1.data.count } + files.reduce(0) { $0 + $1.data.count }
        return total > AgentFile.maxTotalBytes ? .totalTooLarge : nil
    }
}

extension AgentContext {
    /// The attachments the message carries, without their content.
    public var attachmentInfo: [AgentAttachmentInfo] { images.map(\.info) + files.map(\.info) }

    /// Why the attachments of the message cannot go (the limits hold for the images with the files that are images).
    public var attachmentProblem: AgentAttachmentProblem? {
        let (images, files) = normalizedAttachments
        return AgentAttachmentProblem.check(images: images, files: files)
    }

    /// The images of the message, with the files that turned out to be images (by their content) among them, and the
    /// other files.
    var normalizedAttachments: (images: [AgentImage], files: [AgentFile]) {
        var all = images
        var others: [AgentFile] = []
        for file in files {
            if file.kind == .image {
                all.append(
                    AgentImage(
                        id: file.id, name: file.name, mimeType: file.mimeType, data: file.data, source: file.source))
            } else {
                others.append(file)
            }
        }
        return (all, others)
    }
}

extension AgentNoteAccess {
    /// The path of a file inside the vault relative to its root (`nil` for a file outside of it).
    public func vaultPath(of url: URL) -> String? {
        let root = vault.rootURL.standardizedFileURL.resolvingSymlinksInPath().path
        let file = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard file.hasPrefix(root + "/") else { return nil }
        return String(file.dropFirst(root.count + 1))
    }
}

extension AgentImage {
    public var info: AgentAttachmentInfo {
        AgentAttachmentInfo(name: name, kind: .image, mimeType: mimeType, byteCount: data.count)
    }
}
