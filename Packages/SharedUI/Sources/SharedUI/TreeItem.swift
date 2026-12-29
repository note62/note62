import Foundation
import LockKit
import VaultKit

/// A folder or a note in the sidebar tree. A value type that is cheap to copy (children are copy-on-write)
/// and safe to build on a background thread.
///
/// Folders, Markdown notes and other files (attachments) are in the tree, hidden files (`.DS_Store`) are not. The `id` is the vault-relative path
/// in the spelling the file system uses; compare paths through ``VaultPath``.
public struct TreeItem: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable, Hashable {
        case folder
        case note
        /// Any other file: an image, a PDF, ...
        case attachment
    }

    public let id: String
    public let name: String
    public let kind: Kind
    /// Sorted: folders first, then by name in the natural (Finder) order. Empty for notes.
    public let children: [TreeItem]

    public init(id: String, name: String, kind: Kind, children: [TreeItem] = []) {
        self.id = id
        self.name = name
        self.kind = kind
        self.children = children
    }

    public var isFolder: Bool { kind == .folder }

    public var isAttachment: Bool { kind == .attachment }

    /// What the attachment is (images and PDFs have a preview); `.other` for everything else.
    public var attachmentKind: AttachmentKind { AttachmentKind(fileName: name) }

    /// An attachment that is stored encrypted (`photo.jpg.n62lock`, docs/16).
    public var isProtectedAttachment: Bool { kind == .attachment && LockedAttachment.isProtected(name) }

    /// The language of a diagram source file (`.mermaid`, `.mmd`, `.puml`, `.plantuml`), `nil` for everything else.
    /// Such a file is an attachment for the vault (renaming, moving, the trash), but it opens in the editor.
    public var diagramLanguage: DiagramFile? { kind == .attachment ? DiagramFile(fileName: sourceName) : nil }

    public var isDiagram: Bool { diagramLanguage != nil }

    /// A CSV file (docs/22): an attachment for the vault like a diagram file, and it opens in the editor as plain text.
    public var isCSV: Bool { kind == .attachment && CSVFile.isCSV(sourceName) }

    /// The language of a JSON or YAML file (#832): an attachment for the vault, and it opens in the editor as code.
    public var dataFile: DataFile? { kind == .attachment ? DataFile(fileName: sourceName) : nil }

    /// The name that tells what the file holds: `flow.puml` also for the encrypted `flow.puml.n62lock`.
    private var sourceName: String { LockedAttachment.plainName(of: name) ?? name }

    public var isDataFile: Bool { dataFile != nil }

    /// An attachment with neither a preview nor an editor here: a click hands it to the app of the system. A
    /// protected one is never written out readable, so it opens nowhere.
    public var opensInAnotherApp: Bool {
        kind == .attachment && !isEditedSource && !attachmentKind.hasPreview && !isProtectedAttachment
    }

    /// What a tab shows in the editor: a note, or a file of source text the platform edits.
    public var opensInEditor: Bool {
        kind == .note || (isEditedSource && (Self.editsMarkupFiles || !isMarkupFile))
    }

    /// A diagram source, a CSV, JSON or YAML file: edited on every platform (docs/09).
    var isEditedSource: Bool { isDiagram || isCSV || isDataFile }

    /// An XML or HTML file: only the Mac edits them, the iPhone and iPad look at them in Quick Look (an HTML page
    /// is rendered there).
    var isMarkupFile: Bool { dataFile == .xml || dataFile == .html }

    static var editsMarkupFiles: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// A locked note (`Note.md.n62lock`, docs/16): its name is visible, its content is not.
    public var isLocked: Bool { kind == .note && LockedNoteName.isLocked(name) }

    /// `AGENTS.md`, the rules for agents of the vault or of the folder it lies in (#683): the tree gives it an icon of
    /// its own. A locked one (`AGENTS.md.n62lock`) is a locked note, not the rules.
    public var isAgentInstructions: Bool { kind == .note && name == AgentInstructionChain.fileName }

    /// A folder whose name starts with a dot (`.obsidian`, `.github`): it stays in the tree, so links, the index of
    /// attachments and every lookup still see what is inside, but the sidebar and the choice of a folder do not show
    /// it (#613).
    public var isHiddenFolder: Bool { kind == .folder && name.hasPrefix(".") }

    /// Name for display: notes without the `.md` extension (and without `.n62lock`).
    public var displayName: String {
        kind == .note ? LockedNoteName.stem(name) : name
    }

    /// The folder next to notes that holds their attachments (`attachments`, docs/05): a folder of exactly that name
    /// anywhere below the root. A file of that name, or `Attachments` in another spelling, is not one.
    public var isAttachmentsFolder: Bool {
        kind == .folder && !id.isEmpty && name == AttachmentNaming.folderName
    }

    /// The title the sidebar shows (docs/09): the folder of attachments in the language of the app, everything else as
    /// ``displayName``. Display only: the path, links and sync keep `attachments`, and renaming works with the name
    /// on disk.
    public var treeTitle: String {
        isAttachmentsFolder ? String(localized: "Attachments") : displayName
    }

    /// An empty root (`id == ""`).
    public static func emptyRoot(name: String) -> TreeItem {
        TreeItem(id: "", name: name, kind: .folder)
    }

    /// Converts a scanned node.
    public init(node: VaultNode) {
        switch node.kind {
        case .directory:
            // Hidden files (`.DS_Store`, `.gitattributes`) are not content of the vault.
            let visible = node.children.filter { $0.kind == .directory || !$0.name.hasPrefix(".") }
            let items = visible.map { TreeItem(node: $0) }
            self.init(id: node.path, name: node.name, kind: .folder, children: Self.sorted(items))
        case .file:
            let isNote = node.isNote || LockedNoteName.isLocked(node.name)
            self.init(id: node.path, name: node.name, kind: isNote ? .note : .attachment)
        }
    }

    /// Folders first, then names in the natural order (`2.md` before `10.md`, case and diacritics aware).
    static func sorted(_ items: [TreeItem]) -> [TreeItem] {
        items.sorted(by: Self.areInIncreasingOrder)
    }

    static func areInIncreasingOrder(_ lhs: TreeItem, _ rhs: TreeItem) -> Bool {
        if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
        let order = lhs.name.localizedStandardCompare(rhs.name)
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.id < rhs.id
    }

    // MARK: - Lookup

    /// The item at a vault path (`""` is this item itself when it is the root).
    public func item(at path: String) -> TreeItem? {
        var current = self
        for component in VaultPath.components(path) {
            let key = VaultPath.normalized(component)
            guard let next = current.children.first(where: { VaultPath.normalized($0.name) == key }) else {
                return nil
            }
            current = next
        }
        return current
    }

    /// Paths (NFC normalized) of all notes below this item.
    public var notePaths: Set<String> {
        var result = Set<String>()
        collectNotePaths(into: &result)
        return result
    }

    private func collectNotePaths(into result: inout Set<String>) {
        for child in children {
            if child.kind == .note {
                result.insert(VaultPath.normalized(child.id))
            } else {
                child.collectNotePaths(into: &result)
            }
        }
    }

    /// Paths (NFC normalized) of all files, notes and attachments, below this item.
    public var filePaths: Set<String> {
        var result = Set<String>()
        collectFilePaths(into: &result)
        return result
    }

    private func collectFilePaths(into result: inout Set<String>) {
        for child in children {
            if child.isFolder {
                child.collectFilePaths(into: &result)
            } else {
                result.insert(VaultPath.normalized(child.id))
            }
        }
    }

    /// File names (folded: Unicode normalized, lower case) of all files below this item. Attachment names are
    /// unique in the whole vault (docs/05), so a new one must not equal any of these.
    public var fileNames: Set<String> {
        var result = Set<String>()
        func visit(_ item: TreeItem) {
            for child in item.children {
                if child.isFolder {
                    visit(child)
                } else {
                    result.insert(VaultPath.folded(child.name))
                    // A protected attachment (`photo.jpg.n62lock`) takes the name of the plain file as well.
                    if let plain = LockedAttachment.plainName(of: child.name) { result.insert(VaultPath.folded(plain)) }
                }
            }
        }
        visit(self)
        return result
    }

    /// Number of notes below this item.
    public var noteCount: Int {
        children.reduce(0) { $0 + ($1.kind == .note ? 1 : $1.noteCount) }
    }

    // MARK: - Updates

    /// Returns a copy of the tree in which the item at `path` is replaced by `replacement`, inserted when it is
    /// new, or removed when `replacement` is `nil`. Only the items on the way are copied.
    ///
    /// Returns `nil` when a folder on the way to `path` is not in the tree (the caller then rescans the
    /// whole vault).
    public func replacing(path: String, with replacement: TreeItem?) -> TreeItem? {
        let components = VaultPath.components(path)
        if components.isEmpty { return replacement ?? TreeItem.emptyRoot(name: name) }
        return replacing(components[...], with: replacement)
    }

    private func replacing(_ components: ArraySlice<String>, with replacement: TreeItem?) -> TreeItem? {
        guard let head = components.first, kind == .folder else { return nil }
        let key = VaultPath.normalized(head)
        let index = children.firstIndex { VaultPath.normalized($0.name) == key }
        var updated = children
        if components.count == 1 {
            switch (index, replacement) {
            case (let index?, let replacement?): updated[index] = replacement
            case (let index?, nil): updated.remove(at: index)
            case (nil, let replacement?): updated.append(replacement)
            case (nil, nil): return self
            }
        } else {
            guard let index, let child = children[index].replacing(components.dropFirst(), with: replacement) else {
                return nil
            }
            updated[index] = child
        }
        return TreeItem(id: id, name: name, kind: kind, children: Self.sorted(updated))
    }
}

/// File names of locked notes: `Note.md.n62lock` is a note whose content is encrypted.
public enum LockedNoteName {
    static let suffix = ".md." + LockedFile.pathExtension

    /// True for `Note.md.n62lock` (the vault scan reports it as a plain file).
    public static func isLocked(_ name: String) -> Bool {
        name.lowercased().hasSuffix(suffix) && name.count > suffix.count
    }

    /// Whether the editor holds decrypted text for the file `name`: a locked note, or an encrypted diagram, CSV or
    /// data file (#1393). What it writes is encrypted again and no readable form of it is kept.
    static func holdsLockedText(_ name: String) -> Bool {
        if isLocked(name) { return true }
        guard let plain = LockedAttachment.plainName(of: name) else { return false }
        return DiagramFile.isDiagram(plain) || CSVFile.isCSV(plain) || DataFile.isDataFile(plain)
    }

    /// The name without the note extension: `Note.md` and `Note.md.n62lock` both give `Note`. A diagram file keeps its
    /// extension (`flow.puml` and `flow.mmd` are two files, and the extension tells the language).
    public static func stem(_ name: String) -> String {
        if isLocked(name) { return String(name.dropLast(suffix.count)) }
        if DiagramFile.isDiagram(name) || CSVFile.isCSV(name) || DataFile.isDataFile(name) { return name }
        return (name as NSString).deletingPathExtension
    }
}
