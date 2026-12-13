import Foundation
import MarkdownKit
import PreviewKit
import VaultKit

/// `![[flow.puml]]` in a note (docs/04, docs/05): the page draws the diagram of the file with the renderer of the
/// code blocks. The page renders an embedded note from its text (`PreviewEnvironment.embeddedNotes`), so for a
/// diagram file the host gives it the code block of the diagram as that text, at the path
/// ``DiagramFile/embedPath(for:)``.
enum DiagramEmbeds {
    /// The biggest diagram source that is embedded (bytes); a larger file is shown as a missing embed.
    static let maxBytes = 1_000_000

    /// A quick check before the note is parsed: the text names a file with an extension of a diagram.
    static func mightEmbed(_ text: String) -> Bool {
        guard text.contains("![[") else { return false }
        return DiagramFile.allExtensions.contains { text.range(of: "." + $0, options: .caseInsensitive) != nil }
    }

    /// The targets of the embeds of diagrams in the note, as written, without repeats.
    static func targets(in text: String) -> [String] {
        guard mightEmbed(text) else { return [] }
        var seen = Set<String>()
        return MarkdownDocument(text).links.compactMap { link in
            guard link.kind == .embed, link.targetKind == .diagram, seen.insert(link.target).inserted else {
                return nil
            }
            return link.target
        }
    }

    /// The text the page needs for each diagram file that `text` (the note `note`) embeds: the code block of the
    /// diagram, by the path of the page. A file that is missing, too big or not text has no entry, so the page shows
    /// the embed as not found.
    static func texts(in text: String, from note: String, index: NoteLinkIndex, vault: Vault) -> [String: String] {
        var result: [String: String] = [:]
        for target in targets(in: text) {
            guard let found = index.resolveAttachment(target, from: note),
                let language = DiagramFile(fileName: found.path),
                let source = try? vault.readNote(at: found.path, maxBytes: maxBytes)
            else { continue }
            result[DiagramFile.embedPath(for: found.path)] = language.previewMarkdown(for: source)
        }
        return result
    }
}

extension PreviewHost {
    /// Reads the diagram files the shown note embeds and hands them to the page (again after the text, the links
    /// or a file changed). The page is rendered again only when the result differs.
    public func refreshDiagramEmbeds() {
        diagramTask?.cancel()
        guard hasContent, let session, let index = linkIndex else { return }
        let (text, note, vault) = (shownText, shownPath, session.vault)
        guard DiagramEmbeds.mightEmbed(text) || !controller.environment.embeddedNotes.isEmpty else { return }
        diagramTask = Task { [weak self] in
            let texts = await OffMain.job {
                DiagramEmbeds.texts(in: text, from: note, index: index, vault: vault)
            }.value
            guard let self, !Task.isCancelled, controller.environment.embeddedNotes != texts else { return }
            var environment = controller.environment
            environment.embeddedNotes = texts
            controller.environment = environment
            // what the embedded diagrams include is answered together with the shown text
            if texts.values.contains(where: PlantUMLIncludeResolver.mayContainInclude) { refreshTaskViews() }
        }
    }
}
