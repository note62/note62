import Foundation
import UniformTypeIdentifiers
import VaultKit

/// The files of what was shared, copied into the mailbox while the window is open (docs/10). They are never loaded
/// into memory or decoded: an extension has about 120 MB of it.
struct SharedFiles {
    var staging: ShareStaging
    /// Why some files are not in `staging`, each reason once.
    var leftOut: [ShareFileRefusal] = []
    /// Why a copy failed (a full disk).
    var failure: String?

    /// Whether what `provider` holds becomes an attachment, not the address or the text of the note.
    static func isFile(_ provider: NSItemProvider) -> Bool {
        func conforms(_ types: [UTType]) -> Bool {
            types.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        }
        if conforms([.fileURL, .image, .movie, .audio, .pdf, .archive]) { return true }
        // A property list without a file is what the script read in a page of Safari.
        if conforms([.url, .plainText, .propertyList]) { return false }
        return !provider.registeredTypeIdentifiers.isEmpty
    }

    /// Copies the files of `items` into the mailbox; `nil` when there are none, or the window was closed meanwhile.
    @MainActor static func load(from items: [NSExtensionItem], into mailbox: ShareClipMailbox) async -> SharedFiles? {
        let providers = items.flatMap { $0.attachments ?? [] }.filter(isFile)
        guard !providers.isEmpty else { return nil }
        var result = SharedFiles(staging: mailbox.staging())
        for provider in providers {
            if Task.isCancelled {
                result.staging.discard()
                return nil
            }
            // A full share asks no further provider: each would still prepare its file (docs/10).
            if result.staging.isFull {
                if !result.leftOut.contains(.tooMany) { result.leftOut.append(.tooMany) }
                break
            }
            do {
                result.staging = try await copy(provider, into: result.staging)
            } catch let refusal as ShareFileRefusal {
                if !result.leftOut.contains(refusal) { result.leftOut.append(refusal) }
            } catch {
                result.failure = error.localizedDescription
            }
        }
        return result
    }

    @MainActor private static func copy(
        _ provider: NSItemProvider, into staging: ShareStaging
    ) async throws -> ShareStaging {
        // The original file goes before a preview or a text of it, as for a pasted item (docs/05).
        let isFileOfItsOwn = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        if isFileOfItsOwn, let taken = try await copyOriginal(of: provider, into: staging) { return taken }
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        // The content, not the address of the file; an original before a bundle (a Live Photo is a folder).
        let content =
            types.first { type in
                [UTType.image, .movie, .audio, .pdf, .archive].contains { type.conforms(to: $0) }
            } ?? types.first { !$0.conforms(to: .url) }
        // A picture without a file of its own is a photo, like one inserted into a note (docs/05).
        let photo = !isFileOfItsOwn && content.map { $0.conforms(to: .image) && !$0.conforms(to: .svg) } == true
        return try await withCheckedThrowingContinuation { continuation in
            let take: @Sendable (URL?) -> Void = { url in
                // The file may be gone when this returns: it is copied here.
                var next = staging
                do {
                    guard let url, url.isFileURL else { throw ShareFileRefusal.unsupported }
                    try next.add(url, photo: photo)
                    continuation.resume(returning: next)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            if let content {
                _ = provider.loadFileRepresentation(forTypeIdentifier: content.identifier) { url, _ in take(url) }
            } else {
                continuation.resume(throwing: ShareFileRefusal.unsupported)
            }
        }
    }

    /// The file behind the file URL of `provider`; `nil` when it cannot be read, then its content is taken.
    @MainActor private static func copyOriginal(
        of provider: NSItemProvider, into staging: ShareStaging
    ) async throws -> ShareStaging? {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return continuation.resume(returning: nil) }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard FileManager.default.isReadableFile(atPath: url.path) else {
                    return continuation.resume(returning: nil)
                }
                var next = staging
                do {
                    try next.add(url)
                    continuation.resume(returning: next)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
