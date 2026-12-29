import Foundation
import LockKit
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

    /// The diagram file each target of the note's embeds, as written (`/Docs/flow.puml`, `docs/FLOW.puml`), points
    /// to. The page looks the written target up in its link map, so it needs an entry for each of them, also when
    /// the file is named by a path that the link map holds no key for.
    static func files(in text: String, from note: String, index: NoteLinkIndex) -> [String: String] {
        var result: [String: String] = [:]
        for target in targets(in: text) {
            if let found = index.resolveAttachment(target, from: note), isDiagram(found.path) {
                result[target] = found.path
            }
        }
        return result
    }

    /// The path a diagram file is known by (the page, the links): a protected one (`flow.mmd.n62lock`, docs/16) under
    /// its plain name, which is what the note says.
    static func shownPath(_ path: String) -> String { LockedAttachment.plainPath(of: path) ?? path }

    /// Whether `path` (as stored) is a diagram file, protected or not.
    static func isDiagram(_ path: String) -> Bool { DiagramFile.isDiagram(shownPath(path)) }

    /// The link entries of the targets from ``files(in:from:index:)``, by the path of the page.
    static func links(of files: [String: String]) -> [String: PreviewLinkTarget] {
        files.mapValues { PreviewLinkTarget(path: DiagramFile.embedPath(for: shownPath($0)), isAmbiguous: false) }
    }

    /// The text the page needs for each diagram file that `text` (the note `note`) embeds: the code block of the
    /// diagram, by the path of the page. A file that is missing, too big or not text has no entry, so the page shows
    /// the embed as not found.
    static func texts(
        in text: String, from note: String, index: NoteLinkIndex, vault: Vault, session: LockSession? = nil
    ) -> [String: String] {
        texts(of: files(in: text, from: note, index: index), vault: vault, session: session)
    }

    /// The same for files that are resolved already. A protected diagram file is decrypted in memory with `session`;
    /// without it (the vault is locked) it has no entry and the embed shows as not found.
    static func texts(of files: [String: String], vault: Vault, session: LockSession? = nil) -> [String: String] {
        var result: [String: String] = [:]
        for path in Set(files.values) {
            guard let language = DiagramFile(fileName: shownPath(path)), let source = source(path, vault, session)
            else { continue }
            result[DiagramFile.embedPath(for: shownPath(path))] = language.previewMarkdown(for: source)
        }
        return result
    }

    static func source(_ path: String, _ vault: Vault, _ session: LockSession?) -> String? {
        guard LockedAttachment.isProtected(path) else { return try? vault.readNote(at: path, maxBytes: maxBytes) }
        guard let session, !vault.isInClosedJournal(path) else { return nil }
        if case .text(let text) = AttachmentProtection.lockedText(vault, path, session: session, maxBytes: maxBytes) {
            return text
        }
        return nil
    }
}

/// The files of diagrams and of CSV tables that a note embeds: what the page needs to know about them.
struct EmbeddedFiles: Sendable {
    var diagrams: [String: String]
    var csv: CSVEmbeds.Files

    /// The link entries of both, by the target as written.
    var links: [String: PreviewLinkTarget] {
        DiagramEmbeds.links(of: diagrams).merging(CSVEmbeds.links(of: csv)) { diagram, _ in diagram }
    }
}

extension PreviewHost {
    /// The embedded diagram and CSV files of `text` (the note `note`) and the text the page draws for each.
    nonisolated static func embedFiles(
        in text: String, from note: String, index: NoteLinkIndex, vault: Vault, session: LockSession?
    ) -> (EmbeddedFiles, [String: String]) {
        let files = EmbeddedFiles(
            diagrams: DiagramEmbeds.files(in: text, from: note, index: index),
            csv: CSVEmbeds.files(in: text, from: note, index: index))
        var texts = DiagramEmbeds.texts(of: files.diagrams, vault: vault, session: session)
        texts.merge(CSVEmbeds.texts(of: files.csv, vault: vault, session: session)) { diagram, _ in diagram }
        return (files, texts)
    }

    /// Reads the diagram files the shown note embeds and hands them to the page (again after the text, the links
    /// or a file changed). The page is rendered again only when the result differs.
    public func refreshDiagramEmbeds() {
        diagramTask?.cancel()
        guard hasContent, let session, let index = linkIndex else { return }
        let (text, note, vault, unlocked) = (shownText, shownPath, session.vault, session.locks.currentSession)
        guard
            DiagramEmbeds.mightEmbed(text) || CSVEmbeds.mightEmbed(text)
                || !controller.environment.embeddedNotes.isEmpty
        else { return }
        let base = baseLinks
        diagramTask = Task { [weak self] in
            let (files, texts) = await OffMain.job {
                Self.embedFiles(in: text, from: note, index: index, vault: vault, session: unlocked)
            }.value
            let links = files.links
            guard let self, !Task.isCancelled else { return }
            guard controller.environment.embeddedNotes != texts || diagramLinks != links else { return }
            diagramLinks = links
            var environment = controller.environment
            environment.embeddedNotes = texts
            environment.links = base.merging(links) { _, diagram in diagram }
            controller.environment = environment
            // what the embedded diagrams include is answered together with the shown text
            if texts.values.contains(where: PlantUMLIncludeResolver.mayContainInclude) { refreshTaskViews() }
        }
    }
}
