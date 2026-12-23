// EditorKit is built on Linux too, which has no uniform types.
#if canImport(UniformTypeIdentifiers)
import Foundation
import UniformTypeIdentifiers

/// Which pasted or dropped items become attachments on iOS, by their types (the Mac rule: files, or an image
/// without text; a copied web page or table stays text).
public enum AttachmentTypes {
    /// Whether the item with the type identifiers `identifiers` is an attachment. `hasName`: it came with a file
    /// name. `hasText`: what it came with also holds plain text.
    public static func isAttachment(_ identifiers: [String], hasName: Bool, hasText: Bool) -> Bool {
        let types = identifiers.compactMap { UTType($0) }
        if types.contains(where: { $0.conforms(to: .fileURL) }) { return true }
        // A link is data too, but it is pasted as text.
        let data = types.filter { $0.conforms(to: .data) && !$0.conforms(to: .url) }
        if hasName && !data.isEmpty { return true }
        let text: [UTType] = [.text, .rtfd, .flatRTFD]
        return !hasText && data.contains { type in !text.contains { type.conforms(to: $0) } }
    }

    /// Which of the dropped items are attachments. A drag with a piece of text (no file name) is a text drag: its
    /// picture of the text does not become an image.
    public static func dropped(_ items: [(types: [String], hasName: Bool)]) -> [Int] {
        let hasText = items.contains { item in
            !item.hasName && item.types.contains { UTType($0)?.conforms(to: .text) == true }
        }
        return items.indices.filter {
            isAttachment(items[$0].types, hasName: items[$0].hasName, hasText: hasText)
        }
    }
}

#if canImport(UIKit) && !canImport(AppKit)
import UIKit

extension AttachmentTypes {
    static func attachments(in pasteboard: UIPasteboard) -> [NSItemProvider] {
        let hasText = pasteboard.hasStrings
        return pasteboard.itemProviders.filter {
            isAttachment($0.registeredTypeIdentifiers, hasName: $0.suggestedName != nil, hasText: hasText)
        }
    }

    static func attachments(in items: [NSItemProvider]) -> [NSItemProvider] {
        dropped(items.map { ($0.registeredTypeIdentifiers, $0.suggestedName != nil) }).map { items[$0] }
    }
}
#endif
#endif
