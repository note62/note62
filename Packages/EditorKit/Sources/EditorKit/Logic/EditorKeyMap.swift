import Foundation
import MarkdownKit

/// The modifier keys of a shortcut.
public struct KeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let command = KeyModifiers(rawValue: 1)
    public static let shift = KeyModifiers(rawValue: 2)
    public static let option = KeyModifiers(rawValue: 4)
    public static let control = KeyModifiers(rawValue: 8)
}

/// A shortcut as the platforms report it: the key without modifiers (`b`, `1`, `/`, `.`) or one of the names
/// `return`, `tab`, `up`, `down`, and the modifiers.
public struct KeyChord: Sendable, Hashable {
    public var key: String
    public var modifiers: KeyModifiers

    public init(_ key: String, _ modifiers: KeyModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

/// The shortcuts of docs/03 ("Chování kláves"), one table for macOS and for the hardware keyboard of iOS.
public enum EditorKeyMap {
    public static let bindings: [(chord: KeyChord, command: EditorCommand)] = {
        var table: [(KeyChord, EditorCommand)] = [
            (KeyChord("return"), .newline),
            (KeyChord("tab"), .indent),
            (KeyChord("tab", .shift), .outdent),
            (KeyChord("up", .option), .moveUp),
            (KeyChord("down", .option), .moveDown),
            (KeyChord("return", .command), .toggleTask),
            // Rows of a table. ⌘⌫ (the trash) and ⌘↩ are taken, the menus of the app use no ⌥⌘↩ or ⌥⌘⌫.
            (KeyChord("return", [.command, .option]), .tableRow(.insertBelow)),
            (KeyChord("return", [.command, .option, .shift]), .tableRow(.insertAbove)),
            (KeyChord("delete", [.command, .option]), .tableRow(.delete)),
            // Columns of a table: ⌥⌘←/→ are Back/Forward of the app, ⌃⌘←/→ and ⌃⌥←/→ belong to the system.
            (KeyChord("left", [.command, .option, .shift]), .tableColumn(.insertLeft)),
            (KeyChord("right", [.command, .option, .shift]), .tableColumn(.insertRight)),
            (KeyChord("delete", [.command, .option, .control]), .tableColumn(.delete)),
            (KeyChord("left", [.command, .option, .control]), .tableColumn(.moveLeft)),
            (KeyChord("right", [.command, .option, .control]), .tableColumn(.moveRight)),
            (KeyChord(".", [.command, .shift]), .setTask(.inProgress)),
            (KeyChord("-", [.command, .shift]), .setTask(.cancelled)),
            // Not the backtick: ⌘⇧` is the system shortcut that cycles windows backwards.
            (KeyChord(",", [.command, .shift]), .setTask(.postponed)),
            (KeyChord("b", .command), .wrap(.bold)),
            (KeyChord("i", .command), .wrap(.italic)),
            (KeyChord("x", [.command, .shift]), .wrap(.strikethrough)),
            (KeyChord("h", [.command, .shift]), .wrap(.highlight)),
            (KeyChord("k", [.command, .shift]), .link),
            (KeyChord("/", .command), .toggleComment),
        ]
        for level in 1...6 { table.append((KeyChord(String(level), .command), .heading(level))) }
        return table
    }()

    /// The command of a shortcut, or `nil` when the editor does not use it.
    public static func command(for chord: KeyChord) -> EditorCommand? {
        let normalized = KeyChord(chord.key.lowercased(), chord.modifiers)
        return bindings.first { $0.chord == normalized }?.command
    }
}

extension EditorKeyMap {
    /// The key of the title that the system menu of the hardware keyboard (⌘ held on the iPad) shows for a
    /// shortcut, or `nil` for keys that are not menu items (Return, Tab).
    public static func discoverabilityKey(for command: EditorCommand) -> String? {
        switch command {
        case .toggleTask: "shortcut.toggleTask"
        case .setTask(.inProgress): "shortcut.taskInProgress"
        case .setTask(.cancelled): "shortcut.taskCancelled"
        case .setTask(.postponed): "shortcut.taskPostponed"
        case .setTask: nil
        case .wrap(.bold): "shortcut.bold"
        case .wrap(.italic): "shortcut.italic"
        case .wrap(.strikethrough): "shortcut.strikethrough"
        case .wrap(.highlight): "shortcut.highlight"
        case .link: "shortcut.link"
        case .heading(let level): (1...6).contains(level) ? "shortcut.heading.\(level)" : nil
        case .toggleComment: "shortcut.comment"
        case .moveUp: "shortcut.moveUp"
        case .moveDown: "shortcut.moveDown"
        default: tableRowKey(for: command)
        }
    }

    private static func tableRowKey(for command: EditorCommand) -> String? {
        switch command {
        case .tableRow(.insertAbove): "table.insertRowAbove"
        case .tableRow(.insertBelow): "table.insertRowBelow"
        case .tableRow(.delete): "table.deleteRow"
        case .tableColumn(.insertLeft): "table.insertColumnLeft"
        case .tableColumn(.insertRight): "table.insertColumnRight"
        case .tableColumn(.delete): "table.deleteColumn"
        case .tableColumn(.moveLeft): "table.moveColumnLeft"
        case .tableColumn(.moveRight): "table.moveColumnRight"
        default: nil
        }
    }
}
