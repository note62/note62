import Foundation
import LockKit
import VaultKit

/// The rules of the capture desk, the small window under the icon in the menu bar (docs/09, "Ikona v menubaru"): where
/// it writes, what its status line counts and which entries its menu has. Pure, so they are tested without windows;
/// `Note62-macOS` only draws them.
public enum CaptureDesk {
    /// The note the desk writes to, in the Inbox folder (made when the first text is typed).
    public static let noteName = "Capture.md"
    /// The key of the setting "Show icon in the menu bar" in `UserDefaults`.
    public static let iconEnabledKey = "menuBarIconEnabled"
    /// The icon is on until the user turns it off.
    public static let iconEnabledByDefault = true
    /// How many notes the submenu "Recent Notes" lists.
    public static let recentLimit = 5

    /// What the status line of the desk counts.
    public struct Stats: Equatable, Sendable {
        public var lines: Int
        public var words: Int
        public var characters: Int
    }

    /// Lines (a text without a line break is one line, an empty text none; a final line break starts no new line),
    /// words (parts separated by white space) and characters of `text`.
    public static func stats(of text: String) -> Stats {
        guard !text.isEmpty else { return Stats(lines: 0, words: 0, characters: 0) }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        if text.hasSuffix("\n") { lines -= 1 }
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        return Stats(lines: lines, words: words, characters: text.count)
    }

    /// With the icon on, the app keeps running when its last window closes (the icon stays); with it off, it quits as
    /// before.
    public static func quitsAfterLastWindowClosed(iconEnabled: Bool) -> Bool { !iconEnabled }

    /// The setting of the icon as stored (`true` when nothing is stored yet).
    public static func isIconEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: iconEnabledKey) as? Bool ?? iconEnabledByDefault
    }

    /// The index of the first window whose vault is `id`. Vaults are told apart by their ID, never by their name:
    /// two vaults can have the same name.
    public static func windowIndex(forVault id: UUID, among windowVaults: [UUID?]) -> Int? {
        windowVaults.firstIndex { $0 == id }
    }

    // MARK: Menu

    /// What a click on an entry of the menu does (the app maps it onto the windows).
    public enum MenuAction: Hashable, Sendable {
        case newNote
        case addTask
        case openToday
        case openRecent(path: String)
        case search
        case chooseVault(id: UUID)
        case openApp
        case openSettings
        case quit
    }

    /// One entry of the menu of the icon (right click).
    public indirect enum MenuEntry: Equatable, Sendable {
        case action(MenuAction, title: MenuTitle, isEnabled: Bool)
        case submenu(title: MenuTitle, entries: [MenuEntry])
        case separator
    }

    /// The fixed texts of the menu; the app turns them into localized strings. Notes and vaults carry their name.
    public enum MenuTitle: Hashable, Sendable {
        case newNote, addTask, openToday, recentNotes, search, vault, openApp, settings, quit
        case literal(String)
    }

    /// A vault the menu can pick.
    public struct VaultChoice: Equatable, Sendable {
        public var id: UUID
        public var name: String
        public var isCurrent: Bool
        public init(id: UUID, name: String, isCurrent: Bool) {
            self.id = id
            self.name = name
            self.isCurrent = isCurrent
        }
    }

    /// A recently opened note: `title` is shown, `path` identifies it.
    public struct RecentNote: Equatable, Sendable {
        public var path: String
        public var title: String
        public init(path: String, title: String) {
            self.path = path
            self.title = title
        }
    }

    /// The menu of the right click. "Vault" is there only with more than one vault; "Recent Notes" lists at most
    /// ``recentLimit`` notes and is empty (disabled) without any; the notes and tasks need an open vault.
    public static func menu(vaults: [VaultChoice], recents: [RecentNote], hasVault: Bool = true) -> [MenuEntry] {
        var entries: [MenuEntry] = [
            .action(.newNote, title: .newNote, isEnabled: hasVault),
            .action(.addTask, title: .addTask, isEnabled: hasVault),
            .action(.openToday, title: .openToday, isEnabled: hasVault),
        ]
        let recent = recents.prefix(recentLimit).map {
            MenuEntry.action(.openRecent(path: $0.path), title: .literal($0.title), isEnabled: true)
        }
        entries.append(.submenu(title: .recentNotes, entries: recent))
        entries.append(.action(.search, title: .search, isEnabled: hasVault))
        if vaults.count > 1 {
            entries.append(
                .submenu(
                    title: .vault,
                    entries: vaults.map {
                        .action(.chooseVault(id: $0.id), title: .literal($0.name), isEnabled: !$0.isCurrent)
                    }))
        }
        entries.append(.separator)
        entries.append(.action(.openApp, title: .openApp, isEnabled: true))
        entries.append(.action(.openSettings, title: .settings, isEnabled: true))
        entries.append(.separator)
        entries.append(.action(.quit, title: .quit, isEnabled: true))
        return entries
    }
}

extension VaultSession {
    /// The note of the desk: `Capture.md` in the Inbox folder.
    public var captureDeskPath: String {
        VaultPath.join(captureFolder, CaptureDesk.noteName)
    }

    /// Opens `path` after the tree knows it: a note that was just written by another editor (the desk) is not in the
    /// tree until the change is taken in, and `open(_:)` ignores a path the tree does not have.
    public func openAfterRefresh(_ path: String) async {
        await handle([.changed(path)])
        open(path)
    }

    /// Opens the editor of the desk. Its text is the text of `Capture.md`, empty while the note does not exist yet;
    /// the file (and the Inbox folder) is made by the first save, so opening the desk writes nothing. The note is
    /// saved the way the main editor saves (`OpenNote`: a write only while the file is what the editor last saw), so
    /// the same note open in a window is never overwritten. The text of a window's editor is written first.
    /// - Throws: ``QuickCaptureError/locked`` when the note or its folder is locked: nothing is ever written as
    ///   plain text into it. ``QuickCaptureError/failed(message:)`` when the note cannot be read.
    public func openCaptureDeskNote() async throws -> OpenNote {
        vault.refreshFolderRoles(replayingMoves: false)
        applyFolderRoles(to: loadedSettings)
        refreshLockedFolders()
        let path = captureDeskPath
        let folder = VaultPath.parent(of: path)
        guard !isInLockedFolder(folder), !isLockedPath(path),
            root.item(at: path + "." + LockedFile.pathExtension) == nil
        else { throw QuickCaptureError.locked }
        guard !isHeldByMove(path), !isHeldByMove(folder) else { throw QuickCaptureError.failed(message: "") }
        let key = VaultPath.normalized(path)
        for editor in ([openNote] + unsavedClosedNotes.map(Optional.some)).compactMap({ $0 })
        where VaultPath.normalized(editor.path) == key {
            editor.flushNow()
        }
        let vault = vault
        let text: String
        do {
            text = try await OffMain.job { () -> String in
                do { return try vault.readNote(at: path) } catch VaultError.notFound { return "" }
            }.value
        } catch {
            throw QuickCaptureError.failed(message: (error as NSError).localizedDescription)
        }
        return OpenNote(vault: vault, path: path, text: text, autosaveDelay: autosaveDelay)
    }
}
