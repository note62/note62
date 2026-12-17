import AgentKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Where a pasted image comes from: the bytes on the clipboard (PNG, TIFF, ...) or a file copied in the Finder.
public enum AgentImageSource: Sendable {
    case data(Data, name: String?)
    case file(URL)
}

/// Why a pasted image was not attached.
public enum AgentImageRejection: Error, Equatable, Sendable {
    /// Not an image (or one the system cannot read).
    case notAnImage
    /// Too large even after it was scaled down.
    case tooLarge
    /// A protected (locked) file or one hidden from agents: it is never sent.
    case locked
    /// The file could not be read.
    case unreadable
    /// The message already holds the most images.
    case tooMany
    /// The agent does not accept images.
    case unsupportedByAgent

    /// The sentence the panel shows (the catalog of the app translates it).
    public var message: String {
        switch self {
        case .notAnImage: return String(localized: "This is not an image the agent can receive.")
        case .tooLarge:
            let limit = Int64(AgentImage.maxBytes).formatted(.byteCount(style: .binary))
            return String(
                localized: "The image is too large, even after scaling it down. The limit is \(limit) per image.")
        case .locked: return String(localized: "A protected or hidden file is never sent to the agent.")
        case .unreadable: return String(localized: "The image could not be read.")
        case .tooMany: return String(localized: "A message can hold up to \(AgentImage.maxCount) images.")
        case .unsupportedByAgent:
            return String(
                localized:
                    "This agent does not accept images. Choose an agent that does, or describe the image in words.")
        }
    }
}

/// Makes an `AgentImage` of what the person pasted: it decides what is an image, converts what the protocol does not
/// name (TIFF from the clipboard, HEIC, BMP) to PNG and scales down what is over the limit (docs/08, "Obrázky ve
/// zprávě"). Pure functions over bytes and files; no panel state.
public enum AgentImageIntake {
    /// The largest file read at all; a bigger one is refused before it is read into memory.
    public static let maxInputBytes = 40 * 1_048_576
    /// The longest side of an image that is converted or scaled, in pixels; smaller steps follow when it is still big.
    static let edges = [2_048, 1_536, 1_024, 768]

    /// The image types the system can decode (PNG, JPEG, GIF, WebP, TIFF, HEIC, ...). SVG is an image by its type but
    /// not one of these: it is text and goes as a file.
    private static let decodableTypes: [UTType] =
        (CGImageSourceCopyTypeIdentifiers() as? [String] ?? []).compactMap { UTType($0) }

    /// Whether the name of a file says it is an image the agent can be given as one (a file that is not, an SVG
    /// included, goes the way of the other files).
    public static func isImageFile(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) else { return false }
        return decodableTypes.contains { type.conforms(to: $0) }
    }

    /// - Parameters:
    ///   - access: when the vault is known, a file inside it must be one the agent may see.
    public static func image(from source: AgentImageSource, access: AgentNoteAccess? = nil) throws -> AgentImage {
        switch source {
        case .data(let data, let name):
            return try image(data: data, name: name ?? "image")
        case .file(let url):
            guard AgentNoteAccess.isLocked(url.lastPathComponent) == false, access?.canSendImageFile(at: url) ?? true
            else { throw AgentImageRejection.locked }
            // The type decides before the file is read: a text file or a movie is not loaded to find that out.
            guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) else {
                throw AgentImageRejection.notAnImage
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            guard let size else { throw AgentImageRejection.unreadable }
            guard size <= maxInputBytes else { throw AgentImageRejection.tooLarge }
            guard let data = try? Data(contentsOf: url) else { throw AgentImageRejection.unreadable }
            var picture = try image(data: data, name: url.lastPathComponent)
            picture.source = url
            return picture
        }
    }

    static func image(data: Data, name: String) throws -> AgentImage {
        guard !data.isEmpty else { throw AgentImageRejection.notAnImage }
        guard data.count <= maxInputBytes else { throw AgentImageRejection.tooLarge }
        if let type = AgentImage.mimeType(of: data), data.count <= AgentImage.maxBytes {
            return AgentImage(name: name, mimeType: type, data: data)
        }
        // Another format (TIFF, HEIC, ...) or an image over the limit: decoded and written again.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let sourceType = CGImageSourceGetType(source), UTType(sourceType as String)?.conforms(to: .image) == true,
            CGImageSourceGetCount(source) > 0
        else { throw AgentImageRejection.notAnImage }
        let longest = longestSide(of: source)
        for edge in edges {
            guard let picture = scaled(source, to: min(edge, longest)) else { throw AgentImageRejection.notAnImage }
            if let png = encode(picture, as: .png), png.count <= AgentImage.maxBytes {
                return AgentImage(name: name, mimeType: "image/png", data: png)
            }
            if let jpeg = encode(picture, as: .jpeg), jpeg.count <= AgentImage.maxBytes {
                return AgentImage(name: name, mimeType: "image/jpeg", data: jpeg)
            }
        }
        throw AgentImageRejection.tooLarge
    }

    private static func longestSide(of source: CGImageSource) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        return max(width, height, 1)
    }

    private static func scaled(_ source: CGImageSource, to edge: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
        else { return nil }
        let options: [CFString: Any] = type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.8] : [:]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
