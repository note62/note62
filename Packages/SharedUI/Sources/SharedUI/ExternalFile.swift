import Foundation
import Observation
import ThemeKit
import VaultKit

/// Which files Note62 takes from Finder (double click, "Open With", a drop on the icon in the Dock; docs/09). The
/// same list is in the `Info.plist` of the apps.
public enum ExternalFileTypes {
    /// Lowercase, without the dot.
    public static let extensions: [String] =
        ["md", "markdown", "puml", "plantuml", "mmd", "csv"] + DataFile.allCases.flatMap(\.fileExtensions)

    public static func isSupported(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// A theme package (`.note62theme`): Finder hands it over like a note, but it is installed, not opened (docs/14).
    public static func isTheme(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == ThemePackage.fileExtension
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

    /// The kind of the failure without the name of the file, for the log (``ExternalOpenLog``).
    var logReason: String {
        switch self {
        case .unreadable: "unreadable"
        case .tooLarge: "too large"
        case .notText: "not UTF-8 text"
        case .noVault: "no vault"
        case .copyFailed: "copy failed"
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

/// The card a window showed when its vault began opening again (``AppModel/beginOpening()``): the session of the
/// same folder shows the file again. The card itself is kept until then, it holds the access to the file.
struct CarriedExternalFile {
    let card: ExternalFileCard
    /// The folder of the vault whose session showed the card.
    let root: URL
    /// The opening that began then (``AppModel/openRequest``): no later one takes the card.
    let token: Int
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

/// The reads of files from outside the vault (``VaultSession/showExternalFile(_:)``).
struct ExternalFileReads {
    /// Counts the assignments of ``VaultSession/externalFile`` (each navigation makes one) and the reads begun: a file
    /// still being read is dropped when either comes after it.
    var request = 0
    /// How many files are being read: a copy that ends meanwhile does not navigate away from the file that is about
    /// to be shown (issue #858).
    var inProgress = 0
    /// Awaited before a file is read; tests hold the read to end a copy meanwhile.
    var gate: (@MainActor () async -> Void)?
}

extension VaultSession {
    /// The largest file shown in a card.
    nonisolated static let externalFileLimit = 5_000_000

    /// Reads the file and shows it in a card (replaces the one shown). Returns the failure when it cannot be shown.
    @discardableResult
    public func showExternalFile(_ url: URL) async -> ExternalFileFailure? {
        externalReads.inProgress += 1
        defer { externalReads.inProgress -= 1 }
        let name = url.lastPathComponent
        let scope = SecurityScope(url: url)
        // A newer file claims the card: an older read still on its way is dropped, not shown over it (Codex on #1034).
        externalReads.request &+= 1
        let request = externalReads.request
        let limit = Self.externalFileLimit
        await externalReads.gate?()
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
            guard request == externalReads.request else {
                ExternalOpenLog.notice(
                    "read \(data.count) bytes, not shown: a navigation or a newer file came meanwhile")
                return nil
            }
            // Like a view, the card takes the place of the note: the note of the tab is closed (its changes written),
            // so nothing that works on the open note (the preview, the palette, the inspector, the agent) can reach
            // it while the card is shown; closing the card opens it again. The task view would cover the card.
            recordCaret()
            // The window has no tab (all were closed): the card gets one, it has the name of the file and the cross
            // that closes the card (⌘W would close the window otherwise).
            let createsTab = activeTab == nil
            if createsTab { insertTab() }
            noteTask?.cancel()
            pendingReveal = nil
            openAttachmentPath = nil
            commitPendingForms()
            openView = nil
            taskView = nil
            closeOpenNote()
            note = .none
            placeShownCount += 1
            externalFile = ExternalFileCard(url: url, text: text, data: data, vault: vault, scope: scope)
            ExternalOpenLog.notice(
                "card shown in session \(ExternalOpenLog.id(self)): \(data.count) bytes, \(text.count) characters, "
                    + "tab created \(createsTab), tabs \(tabs.count)")
            return nil
        }
    }

    /// Takes the card of a file from outside away (a navigation, a copy, the user closing it); the log says why, so a
    /// card that disappears by itself can be traced (issue #1022). Always assigns: a file being read is not shown
    /// after any navigation (``ExternalFileReads/request``).
    func dropExternalFile(because reason: String) {
        if externalFile != nil {
            // Who navigated: the frames of the app (symbol names only), for a card that the user did not close.
            let callers = Thread.callStackSymbols.dropFirst().prefix(12).map { frame in
                frame.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ")
            }
            ExternalOpenLog.notice(
                "card closed in session \(ExternalOpenLog.id(self)): \(reason); "
                    + "callers: \(callers.joined(separator: " | "))"
            )
        }
        externalFile = nil
    }

    /// The preview has nothing to show: a view, an attachment, the task view or no text at all. The card of a file
    /// from outside has no `openNote`, but it has text (`displayedNote`).
    public var previewIsHidden: Bool {
        openView != nil || openAttachmentPath != nil || displayedNote == nil || taskView != nil
    }

    /// The title of a tab that shows a note: the name of the note (without the extension). The active tab that
    /// shows a file from outside the vault has the name of the file (with the extension, it is not a note of the
    /// vault); the tab itself still holds the note it had before the card.
    public func noteTabTitle(of tab: NoteTab) -> String {
        if let externalFile, tab.id == activeTabID { return externalFile.name }
        guard let path = tab.path else { return "" }
        return LockedNoteName.stem(URL(fileURLWithPath: path).lastPathComponent)
    }

    /// The note whose text the editor and the preview show now: the card of a file from outside, else the open note.
    public var displayedNote: OpenNote? { externalFile?.note ?? openNote }

    /// Closes the card of the file from outside and shows again what the active tab has (its note, a view, a list of
    /// tasks; showing the card cleared the task view).
    public func closeExternalFile() {
        guard externalFile != nil else { return }
        dropExternalFile(because: "closed by the user")
        if let location = activeTab?.history.current { showLocation(location) } else { showEmpty() }
    }
}
