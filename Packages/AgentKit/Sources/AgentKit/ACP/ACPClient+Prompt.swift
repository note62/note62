import Foundation
import VaultKit

extension ACPClient {
    /// The blocks of a prompt: the text of the user, the selection as a quote and the current and attached notes as
    /// links to files (`resource_link`, the agent reads them through `fs/read_text_file`). Notes the agent must not
    /// see (locked, ignored, excluded, outside the vault) are left out and returned in `skipped`.
    public nonisolated func promptBlocks(
        text: String, context: AgentContext = AgentContext()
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
        return (blocks, skipped)
    }
}
