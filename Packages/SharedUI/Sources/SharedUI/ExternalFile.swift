import Foundation
import Observation
import VaultKit

/// Which files Note62 takes from Finder (double click, "Open With", a drop on the icon in the Dock; docs/09). The
/// same list is in the `Info.plist` of the apps.
public enum ExternalFileTypes {
    /// Lowercase, without the dot.
    public static let extensions: [String] = ["md", "markdown", "puml", "plantuml", "mmd", "csv"]

    public static func isSupported(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// Notes (Markdown) are encrypted in a locked folder; the other files are plain, like any attachment (docs/16).
    static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }
}

/// Where a file that Finder opened belongs: into a vault, or nowhere.
public enum ExternalFilePlacement {
    /// The path of `file` below `folder` (components as the file has them), or `nil` when it lies outside. Symbolic
    /// links are resolved on both sides and the case of letters does not matter (a volume of the Mac usually does
    /// not tell `Note.md` from `note.md`).
    public static func relativePath(of file: URL, inFolder folder: URL) -> String? {
        let root = components(of: folder)
        let target = components(of: file)
        guard target.count > root.count else { return nil }
        func fold(_ text: String) -> String { text.precomposedStringWithCanonicalMapping.lowercased() }
        guard zip(root, target).allSatisfy({ fold($0) == fold($1) }) else { return nil }
        return target.dropFirst(root.count).joined(separator: "/")
    }

    private static func components(of url: URL) -> [String] {
        url.resolvingSymlinksInPath().standardizedFileURL.pathComponents.filter { $0 != "/" }
    }

    /// The path of the item in the tree that `relative` means, with the case of letters the tree has; `nil` when
    /// there is no such item.
    @MainActor
    public static func canonicalPath(_ relative: String, in root: TreeItem) -> String? {
        var current = root
        var result: [String] = []
        for component in VaultPath.components(relative) {
            let key = component.precomposedStringWithCanonicalMapping
            guard
                let next = current.children.first(where: {
                    $0.name.precomposedStringWithCanonicalMapping.caseInsensitiveCompare(key) == .orderedSame
                })
            else { return nil }
            result.append(next.name)
            current = next
        }
        return result.isEmpty ? nil : result.joined(separator: "/")
    }

    /// The index of the first folder that holds `file` and the path of the file in it.
    public static func firstFolder(holding file: URL, among folders: [URL]) -> (index: Int, path: String)? {
        for (index, folder) in folders.enumerated() {
            if let path = relativePath(of: file, inFolder: folder) { return (index, path) }
        }
        return nil
    }

    /// The name of the copy of `file` in a vault: the title without the extension and the extension (a `.markdown`
    /// file becomes a `.md` note).
    public static func copyName(of file: URL) -> (title: String, fileExtension: String) {
        let title = file.deletingPathExtension().lastPathComponent
        let ext = file.pathExtension.lowercased()
        return (title, ext == "markdown" ? "md" : ext)
    }
}

/// Why a file from Finder could not be shown or copied. The window shows it as an alert.
public enum ExternalFileFailure: Error, Equatable, Identifiable, Sendable {
    case unreadable(name: String)
    case tooLarge(name: String)
    case notText(name: String)
    /// No vault is open and none is remembered: there is nothing to show the file in.
    case noVault
    case copyFailed(name: String)

    public var id: String {
        switch self {
        case .unreadable(let name): "unreadable:\(name)"
        case .tooLarge(let name): "large:\(name)"
        case .notText(let name): "text:\(name)"
        case .noVault: "novault"
        case .copyFailed(let name): "copy:\(name)"
        }
    }
}

/// Texts of ``ExternalFileFailure``, from the string catalog of the app.
public enum ExternalFileFailureText {
    public static var title: String { String(localized: "Cannot open the file") }

    public static func message(_ failure: ExternalFileFailure) -> String {
        switch failure {
        case .unreadable(let name):
            String(localized: "Note62 cannot read “\(name)”.")
        case .tooLarge(let name):
            String(localized: "“\(name)” is too large to be shown.")
        case .notText(let name):
            String(localized: "“\(name)” is not a text in UTF-8.")
        case .noVault:
            String(localized: "Open a vault first, then open the file again.")
        case .copyFailed(let name):
            String(localized: "“\(name)” could not be copied into the vault.")
        }
    }
}

/// A file from outside the vault shown in a card of the window, read-only (docs/09): its text goes nowhere, it is
/// not indexed and has no history, backlinks or agent. "Copy to Inbox" puts a copy into the vault and replaces the card.
@MainActor
@Observable
public final class ExternalFileCard: Identifiable {
    public let id = UUID()
    public let url: URL
    public let text: String
    /// The bytes of the file as they were read (a copy of a file that is not a note is written from them).
    let data: Data
    /// The text in the editor and the preview. Nothing is written through it: the editor of the card is read-only,
    /// and this writer refuses.
    public let note: OpenNote
    /// A copy is being written.
    public internal(set) var isCopying = false
    /// Why the last copy failed (the app shows it once and clears it).
    public var copyFailure: ExternalFileFailure?
    @ObservationIgnored private let scope: SecurityScope

    init(url: URL, text: String, data: Data, vault: Vault, scope: SecurityScope) {
        self.data = data
        self.url = url
        self.text = text
        self.scope = scope
        struct ReadOnly: Error {}
        note = OpenNote(vault: vault, path: url.lastPathComponent, text: text, writer: { _ in throw ReadOnly() })
    }

    public var name: String { url.lastPathComponent }

    /// The folder of the file, for the strip ("Soubor není ve vaultu").
    public var folderPath: String { url.deletingLastPathComponent().path(percentEncoded: false) }
}

extension VaultSession {
    /// The largest file shown in a card.
    nonisolated static let externalFileLimit = 5_000_000

    /// Reads the file and shows it in a card (replaces the one shown). Returns the failure when it cannot be shown.
    @discardableResult
    public func showExternalFile(_ url: URL) async -> ExternalFileFailure? {
        let name = url.lastPathComponent
        let scope = SecurityScope(url: url)
        let request = externalFileRequest
        let limit = Self.externalFileLimit
        let result = await OffMain.job { () -> Result<(text: String, data: Data), ExternalFileFailure> in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            guard let size else { return .failure(.unreadable(name: name)) }
            guard size <= limit else { return .failure(.tooLarge(name: name)) }
            guard let data = try? Data(contentsOf: url) else { return .failure(.unreadable(name: name)) }
            guard let text = String(data: data, encoding: .utf8) else { return .failure(.notText(name: name)) }
            return .success((text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text, data))
        }.value
        switch result {
        case .failure(let failure):
            return failure
        case .success(let (text, data)):
            // The user went elsewhere (or another file was opened) while the file was read: nothing is shown.
            guard request == externalFileRequest else { return nil }
            // Like a view, the card takes the place of the note: the note of the tab is closed (its changes written),
            // so nothing that works on the open note (the preview, the palette, the inspector, the agent) can reach
            // it while the card is shown; closing the card opens it again. The task view would cover the card.
            recordCaret()
            noteTask?.cancel()
            pendingReveal = nil
            openAttachmentPath = nil
            openView = nil
            taskView = nil
            closeOpenNote()
            note = .none
            externalFile = ExternalFileCard(url: url, text: text, data: data, vault: vault, scope: scope)
            return nil
        }
    }

    /// The note whose text the editor and the preview show now: the card of a file from outside, else the open note.
    public var displayedNote: OpenNote? { externalFile?.note ?? openNote }

    /// Closes the card of the file from outside and shows again what the active tab has (its note, a view, a list of
    /// tasks; showing the card cleared the task view).
    public func closeExternalFile() {
        guard externalFile != nil else { return }
        externalFile = nil
        if let location = activeTab?.history.current { showLocation(location) } else { showEmpty() }
    }

    /// Copies the file of the card into the Inbox folder and opens the copy as a note of the vault. The original
    /// stays as it is; the card is replaced by the copy. Returns the path of the copy, or the failure.
    @discardableResult
    public func copyExternalFileToInbox() async -> Result<String, ExternalFileFailure> {
        guard let card = externalFile, !card.isCopying else { return .failure(.copyFailed(name: "")) }
        let failure = ExternalFileFailure.copyFailed(name: card.name)
        card.isCopying = true
        defer { card.isCopying = false }
        let (title, ext) = ExternalFilePlacement.copyName(of: card.url)
        do {
            let path = try await writeCapturedNote(
                title: title, text: card.text, fileExtension: ext, encrypting: ExternalFileTypes.isMarkdown(card.url),
                verbatim: ExternalFileTypes.isMarkdown(card.url) ? nil : card.data)
            // The card may have been closed or replaced, or the user may have gone elsewhere, while the copy was
            // written: the copy stays in the vault and nothing newer is taken from the user.
            if externalFile === card {
                externalFile = nil
                open(path)
            }
            return .success(path)
        } catch {
            return .failure(failure)
        }
    }
}
