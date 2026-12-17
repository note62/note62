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

    /// The key of the setting "Capture target" in `UserDefaults`.
    public static let targetKey = "menuBarTarget"

    /// The note the desk writes to: the permanent `Capture.md` in the Inbox, or today's daily note.
    public enum Target: String, CaseIterable, Sendable {
        case capture
        case dailyNote
    }

    /// The target as stored; `Capture.md` when nothing (or something unknown) is stored.
    public static func storedTarget(_ defaults: UserDefaults = .standard) -> Target {
        defaults.string(forKey: targetKey).flatMap(Target.init(rawValue:)) ?? .capture
    }

    /// The title of a note made from selected text: its first line (docs/09), `fallback` when nothing is left.
    public static func newNoteTitle(from text: String, fallback: String) -> String {
        NoteIntentPlanner.title(from: text, fallback: fallback)
    }

    /// Whether there is text to share: white space alone is not shared.
    public static func canShare(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `text` written in the note `source` and moved to the note `destination`: the relative destinations of its
    /// Markdown links and images (`[a](Plan.md)`, `![](../img/a.png)`) are written again so that they point to the
    /// same file from the new folder. Links with a scheme, absolute paths, anchors and links that leave the vault
    /// stay as they are.
    public static func rebasingRelativeLinks(in text: String, from source: String, to destination: String) -> String {
        let sourceFolder = VaultPath.parent(of: source)
        let destinationFolder = VaultPath.parent(of: destination)
        guard sourceFolder != destinationFolder, text.contains("](") else { return text }
        // The destination is `<…>` (it may hold spaces) or a run without spaces; a title in quotes may follow.
        let pattern = #"(!?\[[^\]\n]*\]\()(<[^<>\n]*>|[^)\s<]+)((?:\s+(?:"[^"\n]*"|'[^'\n]*'))?\s*\))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let nsText = text as NSString
        var result = ""
        var last = 0
        let literal = codeRanges(in: text)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            // Link-shaped text in code and an escaped bracket is not a link: it stays as typed.
            let at = match.range.location
            let escaped = at > 0 && nsText.character(at: at - 1) == 0x5C
            if escaped || literal.contains(where: { NSLocationInRange(at, $0) }) { continue }
            result += nsText.substring(with: NSRange(location: last, length: match.range.location - last))
            result += nsText.substring(with: match.range(at: 1))
            result += rebased(nsText.substring(with: match.range(at: 2)), from: source, toFolder: destinationFolder)
            result += nsText.substring(with: match.range(at: 3))
            last = NSMaxRange(match.range)
        }
        result += nsText.substring(from: last)
        return result
    }

    /// The ranges of fenced code blocks and inline code spans of `text`.
    private static func codeRanges(in text: String) -> [NSRange] {
        let patterns = [
            #"(?ms)^ {0,3}(```|~~~).*?(?:^ {0,3}\1[^\n]*$|\z)"#,
            #"(?s)(?<!`)(`+)(?!`).+?(?<!`)\1(?!`)"#,
        ]
        let whole = NSRange(location: 0, length: (text as NSString).length)
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }.flatMap {
            $0.matches(in: text, range: whole).map(\.range)
        }
    }

    /// One destination of a link, see ``rebasingRelativeLinks(in:from:to:)``.
    private static func rebased(_ written: String, from note: String, toFolder destinationFolder: String) -> String {
        // `<Plan 1.md>`: the brackets stay around the rewritten path.
        let angle = written.hasPrefix("<") && written.hasSuffix(">") && written.count >= 2
        let target = angle ? String(written.dropFirst().dropLast()) : written
        let result = rebasedPath(target, from: note, toFolder: destinationFolder)
        return angle ? "<" + result + ">" : result
    }

    private static func rebasedPath(_ target: String, from note: String, toFolder destinationFolder: String) -> String {
        let split = target.firstIndex { $0 == "#" || $0 == "?" } ?? target.endIndex
        let path = String(target[..<split])
        let suffix = String(target[split...])
        let scheme = path.firstIndex(of: ":").map { colon in !path[..<colon].contains("/") } ?? false
        guard !path.isEmpty, !path.hasPrefix("/"), !scheme,
            let absolute = VaultSession.relativePath(path, from: note)
        else { return target }
        let targetParts = absolute.split(separator: "/").map(String.init)
        let folderParts = destinationFolder.split(separator: "/").map(String.init)
        var common = 0
        while common < folderParts.count, common < targetParts.count - 1, folderParts[common] == targetParts[common] {
            common += 1
        }
        let up = Array(repeating: "..", count: folderParts.count - common)
        return (up + targetParts[common...]).joined(separator: "/") + suffix
    }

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

    /// Whether a batch of watcher changes may have changed the note at `path`: the note itself, a folder above it
    /// (moved or removed) or a lost event (rescan).
    public static func affects(_ batch: [VaultChange], note path: String) -> Bool {
        let key = VaultPath.normalized(path)
        return batch.contains { change in
            switch change {
            case .changed(let changed): VaultPath.normalized(changed) == key
            case .subtreeChanged(let folder): VaultPath.isDescendant(key, of: VaultPath.normalized(folder))
            case .rescan: true
            }
        }
    }

    // MARK: Shortcut

    /// The key of the global shortcut that opens the desk in `UserDefaults` (the encoded ``Shortcut``; absent means
    /// the default, an empty string means off).
    public static let shortcutKey = "menuBarShortcut"

    /// A global shortcut: a key of the keyboard (its virtual key code) and the modifiers held with it.
    public struct Shortcut: Equatable, Sendable {
        public static let command = 1 << 8
        public static let shift = 1 << 9
        public static let option = 1 << 11
        public static let control = 1 << 12
        /// The modifiers that count; Caps Lock, Fn and the like do not.
        public static let modifierMask = command | shift | option | control

        public var keyCode: Int
        public var modifiers: Int
        /// What the key showed in the layout of the keyboard when it was recorded (a letter, a digit, a sign); the
        /// registration uses the physical key, so only the label depends on the layout. Not part of the identity.
        public var label: String?

        public init(keyCode: Int, modifiers: Int, label: String? = nil) {
            self.keyCode = keyCode
            self.modifiers = modifiers & Self.modifierMask
            let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            self.label = trimmed?.isEmpty == false ? trimmed : nil
        }

        public static func == (lhs: Shortcut, rhs: Shortcut) -> Bool {
            lhs.keyCode == rhs.keyCode && lhs.modifiers == rhs.modifiers
        }

        /// ⌥⌘N.
        public static let standard = Shortcut(keyCode: 45, modifiers: command | option)

        /// A key without ⌘, ⌥ or ⌃ is refused: the shortcut is global and Shift alone would catch ordinary typing.
        public var isValid: Bool { modifiers & (Self.command | Self.option | Self.control) != 0 }

        /// Keys that are the same in every layout.
        private static let specialNames: [Int: String] = [
            36: "↩", 48: "⇥", 123: "←", 124: "→", 125: "↓", 126: "↑", 122: "F1", 120: "F2", 99: "F3", 118: "F4",
            96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]

        /// The US letters, for a shortcut stored without a label (the default).
        private static let usNames: [Int: String] = [
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K", 37: "L",
            46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X",
            16: "Y", 6: "Z", 29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8",
            25: "9",
        ]

        /// The shortcut as the menus of macOS write it, e.g. "⌥⌘N" (modifiers in the order ⌃⌥⇧⌘). `spaceName` is the
        /// localized name of the space bar; a key without a sign is written by its code.
        public func display(spaceName: String = "Space") -> String {
            var text = ""
            if modifiers & Self.control != 0 { text += "⌃" }
            if modifiers & Self.option != 0 { text += "⌥" }
            if modifiers & Self.shift != 0 { text += "⇧" }
            if modifiers & Self.command != 0 { text += "⌘" }
            if keyCode == 49 { return text + spaceName }
            return text + (Self.specialNames[keyCode] ?? label ?? Self.usNames[keyCode] ?? "#\(keyCode)")
        }

        /// The stored form `"<key code>:<modifiers>"`, with `":<label>"` when the key has one.
        public var stored: String { "\(keyCode):\(modifiers)" + (label.map { ":" + $0 } ?? "") }

        public init?(stored: String) {
            let parts = stored.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count >= 2, let key = Int(parts[0]), let modifiers = Int(parts[1]), key >= 0 else {
                return nil
            }
            self.init(keyCode: key, modifiers: modifiers, label: parts.count == 3 ? String(parts[2]) : nil)
            guard isValid else { return nil }
        }
    }

    /// The shortcut as stored: the default when nothing is stored, `nil` when it is off (cleared) or unreadable.
    public static func storedShortcut(_ defaults: UserDefaults = .standard) -> Shortcut? {
        guard let value = defaults.string(forKey: shortcutKey) else { return .standard }
        return Shortcut(stored: value)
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
    public func openCaptureDeskNote(target: CaptureDesk.Target = .capture) async throws -> OpenNote {
        try await openCaptureDeskNote(at: try await deskNotePath(for: target))
    }

    /// The path of the note the desk writes to. Today's daily note is made when it does not exist yet (like opening
    /// it); without daily notes the target is `Capture.md`.
    /// - Throws: ``QuickCaptureError/failed(message:)`` when today's note cannot be made (the target is never
    ///   changed silently: the text would land in another note than the user chose).
    public func deskNotePath(for target: CaptureDesk.Target) async throws -> String {
        guard target == .dailyNote else { return captureDeskPath }
        vault.refreshFolderRoles(replayingMoves: false)
        applyFolderRoles(to: loadedSettings)
        guard dailyNotesEnabled else { return captureDeskPath }
        guard let path = await openDailyNote(reveal: false) else { throw QuickCaptureError.failed(message: "") }
        return path
    }

    /// Opens the editor of the desk on `path` (see ``openCaptureDeskNote(target:)``).
    public func openCaptureDeskNote(at path: String) async throws -> OpenNote {
        vault.refreshFolderRoles(replayingMoves: false)
        applyFolderRoles(to: loadedSettings)
        refreshLockedFolders()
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
