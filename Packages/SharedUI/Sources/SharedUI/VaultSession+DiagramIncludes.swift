import Foundation
import LockKit
import MarkdownKit
import PreviewKit
import VaultKit

extension VaultSession {
    /// Reads the files that `!include` names (docs/04): relative to the note, off the main thread when the
    /// resolver runs there, up to ``PlantUMLIncludeResolver/maxFileBytes`` each, never outside the vault. A file in a
    /// locked folder is read only while the notes are unlocked (the state is the one of now). A protected file
    /// (`common.puml.n62lock`, docs/16) is found under its plain name and read decrypted in memory, only in an unlocked
    /// session; a locked one answers `locked`, and a file is never read as text under its protected name.
    func includeResolver(opensProtected: Bool = true) -> PlantUMLIncludeResolver {
        let vault = vault
        let folders = markedFolders
        let unlocked = opensProtected ? locks.currentSession : nil
        return PlantUMLIncludeResolver { path in
            if unlocked == nil, LockedFolderStorage.isLocked(folder: VaultPath.parent(of: path), among: folders) {
                return .locked
            }
            // A closed journal gives its protected files no key; a file that stayed readable is read (docs/16).
            let session = vault.isInClosedJournal(path) ? nil : unlocked
            return Self.includedFile(path, vault: vault, session: session)
        }
    }

    /// The file `path` as an `!include` sees it.
    nonisolated static func includedFile(_ path: String, vault: Vault, session: LockSession?) -> PlantUMLIncludeFile {
        if path.lowercased().hasSuffix("." + LockedFile.pathExtension) { return .locked }
        do {
            return .text(try vault.readNote(at: path, maxBytes: PlantUMLIncludeResolver.maxFileBytes))
        } catch VaultError.notFound {
            let protected = LockedAttachment.protectedName(for: path)
            // Only a protected attachment: a locked note (`Note.md.n62lock`) is never included as text.
            guard LockedAttachment.isProtected(VaultPath.name(of: protected)),
                AttachmentProtection.regularFile(vault, protected) != nil
            else { return .notFound }
            guard let session else { return .locked }
            let limit = PlantUMLIncludeResolver.maxFileBytes
            switch AttachmentProtection.lockedText(vault, protected, session: session, maxBytes: limit) {
            case .text(let text): return .text(text)
            case .tooLarge: return .tooLarge
            case .unreadable: return .unreadable
            }
        } catch VaultError.fileTooLarge {
            return .tooLarge
        } catch {
            return .unreadable
        }
    }

    /// What the `!include` lines of the PlantUML blocks in the Markdown `text` of the note `notePath` stand for.
    /// Empty (without reading anything) when the text has no `!include`.
    func diagramIncludes(in text: String, notePath: String) async -> [String: PreviewDiagramInclude] {
        guard PlantUMLIncludeResolver.mayContainInclude(text) else { return [:] }
        let resolver = includeResolver()
        return await OffMain.job { resolver.resolve(blocks: Self.plantUMLBlocks(in: text), from: notePath) }.value
    }

    /// The answers for everything the page draws from `text` (the note `path`) and from the notes and diagram files it
    /// embeds (`embedded`, by path), by the path of the text that holds the line: the same line includes another file
    /// in another folder. `nil` when none of the texts can hold an `!include`. Off the main thread.
    func diagramIncludeAnswers(
        text: String, path: String, embedded: [String: String]
    ) async -> [String: [String: PreviewDiagramInclude]]? {
        guard Self.mayInclude(text: text, embedded: embedded) else { return nil }
        let resolver = includeResolver()
        return await OffMain.job { Self.includeAnswers(resolver, text: text, path: path, embedded: embedded) }.value
    }

    /// The same, on the calling thread: for an export, which asks for its answers and needs them at once.
    func diagramIncludeAnswersNow(
        text: String, path: String, embedded: [String: String], opensProtected: Bool = true
    ) -> [String: [String: PreviewDiagramInclude]]? {
        guard Self.mayInclude(text: text, embedded: embedded) else { return nil }
        let resolver = includeResolver(opensProtected: opensProtected)
        return Self.includeAnswers(resolver, text: text, path: path, embedded: embedded)
    }

    /// The PlantUML blocks of a note, found by the Markdown parser of the app (`Fixtures/Conformance/plantuml-blocks.json`
    /// checks that they are the ones the page draws), so a quote, a list item or an unclosed fence is not guessed again.
    nonisolated static func plantUMLBlocks(in text: String) -> [String] {
        guard PlantUMLIncludeResolver.mayContainInclude(text) else { return [] }
        return MarkdownDocument(text).codeBlocks.filter { $0.kind == .plantuml }.map(\.content)
    }

    private nonisolated static func mayInclude(text: String, embedded: [String: String]) -> Bool {
        let may = PlantUMLIncludeResolver.mayContainInclude
        return may(text) || embedded.values.contains(where: may)
    }

    private nonisolated static func includeAnswers(
        _ resolver: PlantUMLIncludeResolver, text: String, path: String, embedded: [String: String]
    ) -> [String: [String: PreviewDiagramInclude]] {
        var answers: [String: [String: PreviewDiagramInclude]] = [:]
        for (embedPath, source) in embedded where PlantUMLIncludeResolver.mayContainInclude(source) {
            // a diagram file is embedded as a note of its own; its includes are relative to the file
            let file = DiagramFile.filePath(fromEmbedPath: embedPath) ?? embedPath
            answers[embedPath] = resolver.resolve(blocks: plantUMLBlocks(in: source), from: file)
        }
        answers[path] = resolver.resolve(blocks: plantUMLBlocks(in: text), from: path)
        return answers
    }
}
