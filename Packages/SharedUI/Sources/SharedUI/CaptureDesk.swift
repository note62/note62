import Foundation
import IndexKit
import LockKit
import VaultKit
import os

/// The rules of the capture desk, the small window under the icon in the menu bar (docs/09, "Ikona v menubaru"): where
/// it writes, what its status line counts and which entries its menu has. Pure, so they are tested without windows;
/// `Note62-macOS` only draws them.
public enum CaptureDesk {
    /// Diagnostics of "Open in Note62" (no note content, no paths): `log stream --predicate 'category == "capture-open"'`.
    public static let log = Logger(subsystem: "app.note62", category: "capture-open")

    /// The name a new quick note gets, by the language of the app at the moment it is made (never changed later:
    /// a vault is synchronized between devices in different languages, and there must not be two notes).
    /// - Parameter localization: the language of the app, `cs` or anything else (English).
    public static func defaultNoteName(
        localization: String = Bundle.main.preferredLocalizations.first ?? "en"
    ) -> String {
        localization.hasPrefix("cs") ? "Zápisník.md" : "Scratchpad.md"
    }
    /// A press of the mouse outside of the desk that closed it.
    public struct Press: Equatable, Sendable {
        /// Where, in screen coordinates.
        public var location: CGPoint
        /// How many presses of the left button the system had counted, this one included.
        public var count: UInt32

        public init(location: CGPoint, count: UInt32) {
            (self.location, self.count) = (location, count)
        }
    }

    /// Whether the click now being handled on the icon is the one whose press closed the desk: the icon acts on the
    /// release, when the desk is gone already, and would open it again. `count`: the presses counted by now.
    public static func closedByThisClick(_ press: Press?, count: UInt32, iconFrame: CGRect?) -> Bool {
        guard let press, let iconFrame, press.count == count else { return false }
        // The top edge of the screen belongs to the icon, which `CGRect.contains` would leave out.
        return press.location.x >= iconFrame.minX && press.location.x < iconFrame.maxX
            && press.location.y >= iconFrame.minY && press.location.y <= iconFrame.maxY
    }

    /// The key of the setting "Show icon in the menu bar" in `UserDefaults`.
    public static let iconEnabledKey = "menuBarIconEnabled"
    /// The icon is on until the user turns it off.
    public static let iconEnabledByDefault = true
    /// How many notes the submenu "Recent Notes" lists.
    public static let recentLimit = 5

    /// The size of the window: the note is an editor, the quick task is one field and a row of chips, as high as
    /// they are.
    public static func size(for mode: CaptureDeskModel.Mode) -> CGSize {
        switch mode {
        case .note: CGSize(width: 500, height: 400)
        case .task: CGSize(width: 500, height: 121)
        }
    }

    /// The key of the setting "Capture target" in `UserDefaults`.
    public static let targetKey = "menuBarTarget"

    /// The note the desk writes to: the quick note of the vault (a role, `captureDeskPath`), or today's daily note.
    public enum Target: String, CaseIterable, Sendable {
        case capture
        case dailyNote
    }

    /// The target as stored; the quick note when nothing (or something unknown) is stored.
    public static func storedTarget(_ defaults: UserDefaults = .standard) -> Target {
        defaults.string(forKey: targetKey).flatMap(Target.init(rawValue:)) ?? .capture
    }

    /// Whether there is text to share: white space alone is not shared.
    public static func canShare(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What the status line of the desk counts.
    public struct Stats: Equatable, Sendable {
        public var lines: Int
        public var words: Int
        public var characters: Int
    }

    /// The place of the cursor at the very end of `text`: the 0-based line and the column (in UTF-16 units) on it.
    /// After a final line break it is the empty line below, so typing continues there.
    public static func endOfText(_ text: String) -> (line: Int, column: Int) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return (max(lines.count - 1, 0), lines.last?.utf16.count ?? 0)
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

    /// The index of the window that shows the vault `id`: the window the user works in (`activeWindow`) when it has
    /// that vault, else the first window that has it. Vaults are told apart by their ID, never by their name: two
    /// vaults can have the same name.
    public static func windowIndex(forVault id: UUID, among windowVaults: [UUID?], activeWindow: Int? = nil) -> Int? {
        if let activeWindow, windowVaults.indices.contains(activeWindow), windowVaults[activeWindow] == id {
            return activeWindow
        }
        return windowVaults.firstIndex { $0 == id }
    }

    /// Where the session of the desk comes from.
    public enum DeskSource: Equatable, Sendable {
        /// The window at this index of the open windows.
        case window(Int)
        /// The session the icon opened itself (the app runs without a window for the vault).
        case standalone
        /// No vault.
        case none
    }

    /// Whether the session the icon opened itself is out of date: another vault was opened last since (in a window
    /// that is closed now), so the desk must not keep writing to, and synchronizing, the old one.
    public static func isStale(standaloneVault: UUID?, lastVault: UUID?) -> Bool {
        guard let standaloneVault, let lastVault else { return false }
        return standaloneVault != lastVault
    }

    /// Which session the desk uses: the window the user works in (`activeWindow`, an index), else the session of
    /// the icon.
    public static func deskSource(windowVaults: [UUID?], activeWindow: Int?, standaloneVault: UUID?) -> DeskSource {
        if let activeWindow, windowVaults.indices.contains(activeWindow), windowVaults[activeWindow] != nil {
            return .window(activeWindow)
        }
        return standaloneVault != nil ? .standalone : .none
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

    // MARK: Menu

    /// What a click on an entry of the menu does (the app maps it onto the windows).
    public enum MenuAction: Hashable, Sendable {
        case newNote
        case addTask
        case openToday
        case openRecent(path: String)
        case search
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
        case newNote, addTask, openToday, recentNotes, search, openApp, settings, quit
        case literal(String)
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

    /// The menu of the right click. "Recent Notes" lists at most ``recentLimit`` notes and is empty (disabled)
    /// without any; the notes and tasks need an open vault.
    public static func menu(recents: [RecentNote], hasVault: Bool = true) -> [MenuEntry] {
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
        entries.append(.separator)
        entries.append(.action(.openApp, title: .openApp, isEnabled: true))
        entries.append(.action(.openSettings, title: .settings, isEnabled: true))
        entries.append(.separator)
        entries.append(.action(.quit, title: .quit, isEnabled: true))
        return entries
    }
}

extension VaultSession {
    /// The note of the desk, the quick note of the vault (#846): the path stored in `vault.json` (it follows renames
    /// and moves). Without one the note is new and gets the default name of the language of the app (`Zápisník.md`,
    /// `Scratchpad.md`) in the Inbox folder.
    public var captureDeskPath: String {
        if let stored = vault.loadQuickNote() { return stored }
        return VaultPath.join(captureFolder, CaptureDesk.defaultNoteName())
    }

    /// Chooses the note of the quick note (`nil` takes the choice away: the default applies again). Returns false
    /// when `vault.json` could not be written.
    @discardableResult
    public func setQuickNote(_ path: String?) -> Bool {
        do { try vault.setQuickNote(path) } catch { return false }
        return true
    }

    /// The item of the tree that is the quick note `path` (the role is the logical path): the note itself, or the file
    /// of the locked note beside the name (`Ideas.md.n62lock`). `nil` when the note does not exist.
    public func quickNoteTreePath(_ path: String) -> String? {
        [path, path + "." + LockedFile.pathExtension].first { root.item(at: $0) != nil }
    }

    /// The notes the quick note can be chosen from: Markdown notes (locked ones too), not the editable attachments
    /// (JSON, YAML, diagrams) that quick open lists, because the desk is a Markdown editor and would write into them.
    public func quickNoteCandidates() async -> [QuickOpenCandidate] {
        await quickOpenCandidates().filter { root.item(at: $0.path)?.kind == .note }
    }

    /// Gives the vault the implicit quick note as its role (see ``captureDeskPath``) before something that only follows
    /// a stored role happens to it, such as a rename in Settings. `nil` when `vault.json` could not be written.
    public func adoptedQuickNotePath() -> String? {
        try? vault.adoptQuickNote(captureDeskPath)
    }

    /// The quick note, given to the vault as a role when it has none yet (the file is still made by the first save),
    /// so that the name stays when the language of the app changes and a rename is followed.
    private func resolvedQuickNote() -> String {
        let path = captureDeskPath
        return (try? vault.adoptQuickNote(path)) ?? path
    }

    /// Opens `path` after the tree knows it: a note that was just written by another editor (the desk) is not in the
    /// tree until the change is taken in, and `open(_:)` ignores a path the tree does not have.
    /// - Parameter asNewNote: the person asked for a new note: it opens to be written in (`openCreated`).
    public func openAfterRefresh(_ path: String, asNewNote: Bool = false) async {
        // The folder too: a note in a folder that is new to the tree is not found by its own change alone.
        let folder = VaultPath.parent(of: path)
        await handle(folder.isEmpty ? [.changed(path)] : [.changed(path), .subtreeChanged(folder)])
        var found = root.item(at: path)
        let log = CaptureDesk.log
        // A new note the desk showed empty was never written (an editor without changes writes nothing), so the
        // window has no file to open. The note is made empty, like a new note made in the window.
        var created = false
        if found == nil, await makeEmptyNoteIfMissing(path) {
            created = true
            await handle([.changed(path), .subtreeChanged(VaultPath.parent(of: path))])
            found = root.item(at: path)
        }
        let editable = found?.opensInEditor == true
        let onDisk = FileManager.default.fileExists(atPath: vault.rootURL.appendingPathComponent(path).path)
        let excluded = vault.isExcluded(path, isDirectory: false)
        let parentFound = root.item(at: VaultPath.parent(of: path)) != nil
        log.info(
            """
            open after refresh: item found \(found != nil, privacy: .public), editable \(editable, privacy: .public), \
            tabs \(self.tabs.count, privacy: .public), task view \(self.taskView != nil, privacy: .public), \
            outside file \(self.externalFile != nil, privacy: .public), on disk \(onDisk, privacy: .public), \
            excluded \(excluded, privacy: .public), created \(created, privacy: .public), \
            components \(VaultPath.components(path).count, privacy: .public), \
            parent in tree \(parentFound, privacy: .public)
            """)
        if asNewNote { openCreated(path) } else { open(path) }
        if openNotePath.map(VaultPath.normalized) != VaultPath.normalized(path) {
            let reason = found == nil ? "not in the tree" : "refused or parked"
            log.error("open after refresh: the note is not open afterwards, reason \(reason, privacy: .public)")
        }
    }

    /// Makes `path` an empty note when nothing is there (never over a file that exists or appeared meanwhile).
    /// - Returns: whether the note was made.
    private func makeEmptyNoteIfMissing(_ path: String) async -> Bool {
        // The protection may have changed since the desk loaded (another device): nothing plain goes into it.
        refreshLockedFolders()
        guard !isInLockedFolder(VaultPath.parent(of: path)), !isLockedPath(path) else { return false }
        let vault = vault
        return await OffMain.job { () -> Bool in
            guard !vault.isExcluded(path, isDirectory: false) else { return false }
            do {
                _ = try vault.readNote(at: path)
                return false
            } catch VaultError.notFound {
                return (try? vault.writeNote(StableNoteID.newNote(""), to: path, ifUnchangedFrom: "")) != nil
            } catch {
                return false
            }
        }.value
    }

    /// Opens the editor of the desk. Its text is the text of the quick note, empty while the note does not exist yet;
    /// the file (and the Inbox folder) is made by the first save, so opening the desk writes nothing. The note is
    /// saved the way the main editor saves (`OpenNote`: a write only while the file is what the editor last saw), so
    /// the same note open in a window is never overwritten. The text of a window's editor is written first.
    /// - Throws: ``QuickCaptureError/locked`` when the note or its folder is locked: nothing is ever written as
    ///   plain text into it. ``QuickCaptureError/failed(message:)`` when the note cannot be read.
    public func openCaptureDeskNote(target: CaptureDesk.Target = .capture) async throws -> OpenNote {
        try await openCaptureDeskNote(at: try await deskNotePath(for: target))
    }

    /// The path of the note the desk writes to. Today's daily note is made when it does not exist yet (like opening
    /// it); without daily notes the target is the quick note.
    /// - Throws: ``QuickCaptureError/failed(message:)`` when today's note cannot be made (the target is never
    ///   changed silently: the text would land in another note than the user chose).
    public func deskNotePath(for target: CaptureDesk.Target) async throws -> String {
        // The roles first: a synchronized change of the Inbox counts before the periodic refresh sees it.
        vault.refreshFolderRoles(replayingMoves: false)
        applyFolderRoles(to: loadedSettings)
        guard target == .dailyNote, dailyNotesEnabled else { return resolvedQuickNote() }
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
        // The desk shows the body only: its saves keep the frontmatter of the file as it is then, the stable ID
        // included, and a note its first save creates gets a random ID (docs/02, "New notes"; docs/09).
        return OpenNote(vault: vault, path: path, text: text, autosaveDelay: autosaveDelay, hidesFrontmatter: true)
    }
}
