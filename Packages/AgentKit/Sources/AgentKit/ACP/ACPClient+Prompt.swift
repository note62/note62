import Foundation
import VaultKit

extension ACPClient {
    /// The blocks of a prompt: the text of the user, the selection as a quote and the current and attached notes as
    /// links to files (`resource_link`, the agent reads them through `fs/read_text_file`). Notes the agent must not
    /// see (locked, ignored, excluded, outside the vault) are left out and returned in `skipped`.
    ///
    /// The images of the context go as `image` blocks (base64, no path), but only when the agent announced
    /// `promptCapabilities.image` (`acceptsImages`) and the image does not come from a locked file; an image left out
    /// is returned in `skipped` by its name, never dropped silently.
    public nonisolated func promptBlocks(
        text: String, context: AgentContext = AgentContext(), acceptsImages: Bool = false,
        acceptsEmbeddedContext: Bool = false
    ) -> (blocks: [ACPPromptBlock], skipped: [String]) {
        var blocks: [ACPPromptBlock] = [.text(text)]
        var skipped: [String] = []
        func usable(_ path: String) -> String? {
            // The plaintext file has to be there: a note locked after its selection was captured has only the locked
            // file left, and the cached text must not reach the agent (the same check as `AgentSession` makes).
            guard let normalized = try? access.normalizedPath(path), access.canUseNow(normalized) else {
                skipped.append(path)
                return nil
            }
            return normalized
        }
        if let selection = context.selection, let path = usable(selection.path) {
            let quote = String(selection.text.prefix(configuration.maxSelectionCharacters))
                .split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
            blocks.append(.text("Selected text from \(path):\n\n\(quote)"))
        }
        var linked = Set<String>()
        let root = access.vault.rootURL.standardizedFileURL
        for path in ([context.currentNote].compactMap { $0 } + context.attachedNotes) {
            guard let normalized = usable(path), linked.insert(normalized).inserted else { continue }
            let url = root.appendingPathComponent(normalized)
            blocks.append(
                configuration.isRemote
                    ? .vaultNote(normalized)
                    : .resourceLink(uri: url.absoluteString, name: url.lastPathComponent, mimeType: "text/markdown"))
        }
        let (images, files) = context.normalizedAttachments
        for image in images {
            // The rules are asked again now: a folder excluded after the paste stops an image read from it.
            let allowed = image.source.map { access.canSendImageFile(at: $0) } ?? true
            if acceptsImages, !image.isLocked, allowed, AgentImage.supportedMimeTypes.contains(image.mimeType) {
                blocks.append(.image(data: image.data, mimeType: image.mimeType))
            } else {
                skipped.append(image.name)
            }
        }
        for file in files {
            if let block = fileBlock(file, acceptsEmbeddedContext: acceptsEmbeddedContext, linked: &linked) {
                blocks.append(block)
            } else if !linked.contains(file.id.uuidString) {
                skipped.append(file.name)
            }
        }
        return (blocks, skipped)
    }

    /// The block of one attached file, or `nil` when it cannot go (a protected or hidden file, or no way to give the
    /// agent its content). A file of the vault goes as a link like an attached note (the agent reads it itself), any
    /// other file with its content when the agent takes embedded resources, otherwise as a `file://` link to the file
    /// the person chose. A remote agent never gets a local path: it gets the content or nothing.
    private nonisolated func fileBlock(
        _ file: AgentFile, acceptsEmbeddedContext: Bool, linked: inout Set<String>
    ) -> ACPPromptBlock? {
        let allowed = file.source.map { access.canSendImageFile(at: $0) } ?? true
        guard !file.isLocked, allowed else { return nil }
        if !configuration.isRemote, let source = file.source {
            if let path = access.vaultPath(of: source) {
                guard linked.insert(path).inserted else {
                    // The note is linked already: nothing more to say about this file.
                    linked.insert(file.id.uuidString)
                    return nil
                }
                let url = access.vault.rootURL.standardizedFileURL.appendingPathComponent(path)
                return .resourceLink(uri: url.absoluteString, name: file.name, mimeType: file.mimeType)
            }
            if !acceptsEmbeddedContext {
                return .resourceLink(
                    uri: source.standardizedFileURL.absoluteString, name: file.name, mimeType: file.mimeType)
            }
        }
        guard acceptsEmbeddedContext else { return nil }
        let uri = "attachment:///" + (file.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "file")
        return file.kind == .text
            ? .resourceText(uri: uri, mimeType: file.mimeType, text: file.text)
            : .resourceBlob(uri: uri, mimeType: file.mimeType, data: file.data)
    }
}
