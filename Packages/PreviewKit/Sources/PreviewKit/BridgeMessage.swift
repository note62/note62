import Foundation

/// The revision of the document and the note a line-bound message was rendered from. The host keeps editing
/// while a message is on its way; a message about an older revision refers to stale line numbers.
struct DocumentStamp: Equatable {
    var revision: Int
    var note: String
}

/// A message from the page, after validation. Raw HTML in a note can make the page post any of these (a
/// forged `<button class="task-circle">` is enough), so nothing is trusted: the frame must be the main frame,
/// every number, path and URL is checked here, and line-bound messages carry the stamp of their document.
enum BridgeMessage {
    case ready
    case console(String)
    case rendered([String: Any])
    case diagramsDone([String: Any])
    case toggleTask(line: Int, stamp: DocumentStamp)
    /// A circle in a ```` ```tasks ```` block: a task of any note, as the index knew it (`source` is its line then).
    case toggleViewTask(path: String, line: Int, source: String, stamp: DocumentStamp)
    /// The button of a ```` ```view ```` block: open its view in the window. `key` names the block in
    /// `PreviewEnvironment.viewBlocks`; the host looks the definition up itself.
    case openViewBlock(key: String, stamp: DocumentStamp)
    /// ⌥-click: the reader wants the editor at the spot that was clicked.
    case editAt(PreviewEditPoint, stamp: DocumentStamp)
    /// What the reader has selected, as source lines (`nil` for no selection).
    case selection(lines: ClosedRange<Int>?, stamp: DocumentStamp)
    case openNote(path: String?, target: String, fragment: String)
    /// The source link of a task in a ```` ```tasks ```` block: the note `path`, opened with `line` (0-based) shown.
    case openNoteAtLine(path: String, line: Int)
    case openURL(URL)
    /// A clicked tag of the text, its name without `#`.
    case openTag(String)
    /// A tapped picture of the vault.
    case openImage(path: String, occurrence: Int?)
    case scrolled(line: Double)
    /// The reader opened the context menu: what is under the pointer.
    case contextMenu(PreviewMenuContext, stamp: DocumentStamp)

    static let maxLine = 100_000_000
    static let maxPathLength = 4096
    static let maxTextLength = 2048
    /// The word under a ⌥-click; a longer run of letters is not a word to look for in a line.
    static let maxWordLength = 200
    /// A task line is one line of a note; longer ones are not a task a view could have shown.
    static let maxSourceLength = 16384
    static let maxURLLength = 8192
    static let maxConsoleLength = 1000
    /// Schemes a link in a note may open outside the app.
    static let openableSchemes: Set<String> = ["http", "https", "mailto"]

    /// Validates a message body. Returns nil for anything that is not exactly one of the known messages.
    static func parse(_ body: Any, isMainFrame: Bool) -> BridgeMessage? {
        guard isMainFrame, let body = body as? [String: Any], let type = body["type"] as? String else { return nil }
        switch type {
        case "ready":
            return .ready
        case "console", "rendered", "diagramsDone":
            return parseDiagnostics(type, body)
        case "toggleTask":
            guard let line = integer(body["line"], in: 0...maxLine), let stamp = stamp(body) else { return nil }
            return .toggleTask(line: line, stamp: stamp)
        case "editAt", "selection":
            return parsePosition(type, body)
        case "toggleViewTask", "openViewBlock", "contextMenu":
            return parseViewMessage(type, body)
        case "openNote":
            return openNote(body)
        case "openNoteAtLine", "openImage":
            return parsePath(type, body)
        case "openURL":
            guard let text = body["url"] as? String, let url = openableURL(text) else { return nil }
            return .openURL(url)
        case "openTag":
            return openTag(body)
        case "scrolled":
            guard let line = (body["line"] as? NSNumber).flatMap(finiteNumber), line >= 0, line <= Double(maxLine)
            else { return nil }
            return .scrolled(line: line)
        default:
            return nil
        }
    }

    /// A tag is one run of characters as short as a word; anything else was not made by the page.
    private static func openTag(_ body: [String: Any]) -> BridgeMessage? {
        guard let name = body["name"] as? String, !name.isEmpty, name.count <= maxWordLength,
            !name.contains(where: \.isWhitespace)
        else { return nil }
        return .openTag(name)
    }

    /// The messages that name a file of the vault: the source link of a task and a tapped picture.
    private static func parsePath(_ type: String, _ body: [String: Any]) -> BridgeMessage? {
        guard let path = body["path"] as? String, isVaultRelativePath(path) else { return nil }
        if type == "openImage" {
            return .openImage(path: path, occurrence: integer(body["occurrence"], in: 0...maxLine))
        }
        guard let line = integer(body["line"], in: 0...maxLine) else { return nil }
        return .openNoteAtLine(path: path, line: line)
    }

    /// The spot of a ⌥-click and the selection: source lines, so they carry the stamp of their document.
    private static func parsePosition(_ type: String, _ body: [String: Any]) -> BridgeMessage? {
        guard let stamp = stamp(body) else { return nil }
        if type == "selection" {
            if body["start"] is NSNull || body["start"] == nil {
                return body["end"] is NSNull || body["end"] == nil ? .selection(lines: nil, stamp: stamp) : nil
            }
            guard let start = integer(body["start"], in: 0...maxLine),
                let end = integer(body["end"], in: start...maxLine)
            else { return nil }
            return .selection(lines: start...end, stamp: stamp)
        }
        guard let line = integer(body["line"], in: 0...maxLine) else { return nil }
        var point = PreviewEditPoint(line: line)
        if let word = body["word"], !(word is NSNull) {
            guard let word = text(word, maxLength: maxWordLength), !word.isEmpty,
                let occurrence = integer(body["occurrence"], in: 0...maxLine),
                let offset = integer(body["offset"], in: 0...word.utf16.count)
            else { return nil }
            point.word = word
            point.occurrence = occurrence
            point.offset = offset
        }
        // the position in the source comes whole or not at all
        let sourceLine = body["sourceLine"], sourceColumn = body["sourceColumn"]
        if sourceLine != nil || sourceColumn != nil {
            guard let sourceLine = integer(sourceLine, in: 0...maxLine),
                let sourceColumn = integer(sourceColumn, in: 0...maxLine)
            else { return nil }
            point.source = PreviewSourcePosition(line: sourceLine, column: sourceColumn)
        }
        return .editAt(point, stamp: stamp)
    }

    /// The messages of the ```` ```tasks ```` and ```` ```view ```` blocks, and the one of the context menu.
    private static func parseViewMessage(_ type: String, _ body: [String: Any]) -> BridgeMessage? {
        guard let stamp = stamp(body) else { return nil }
        if type == "contextMenu" { return menuContext(body).map { .contextMenu($0, stamp: stamp) } }
        if type == "openViewBlock" {
            guard let key = text(body["key"], maxLength: maxSourceLength) else { return nil }
            return .openViewBlock(key: key, stamp: stamp)
        }
        guard let line = integer(body["line"], in: 0...maxLine), let path = body["path"] as? String,
            isVaultRelativePath(path), let source = text(body["source"] ?? "", maxLength: maxSourceLength)
        else { return nil }
        return .toggleViewTask(path: path, line: line, source: source, stamp: stamp)
    }

    /// Reports of the page (errors, timings).
    private static func parseDiagnostics(_ type: String, _ body: [String: Any]) -> BridgeMessage? {
        switch type {
        case "console":
            guard let text = body["text"] as? String else { return nil }
            return .console(String(text.prefix(maxConsoleLength)))
        case "rendered":
            return .rendered(body["timings"] as? [String: Any] ?? [:])
        default:
            return .diagramsDone(body["stats"] as? [String: Any] ?? [:])
        }
    }

    // MARK: context menu

    /// The description of the spot of the context menu. A part that is not valid is dropped, the menu then simply
    /// does not offer it (a forged message can make the page ask for a menu, nothing more).
    private static func menuContext(_ body: [String: Any]) -> PreviewMenuContext? {
        guard let selection = body["selection"] as? Bool else { return nil }
        var context = PreviewMenuContext(hasSelection: selection)
        if let line = body["line"] { context.line = integer(line, in: 0...maxLine) }
        if let task = body["task"] as? [String: Any] { context.task = menuTask(task) }
        if let link = body["link"] as? [String: Any] { context.link = menuLink(link) }
        if let source = body["image"] as? String { context.image = imageURL(source) }
        return context
    }

    private static func menuTask(_ body: [String: Any]) -> PreviewMenuContext.Task? {
        guard let name = body["state"] as? String, let state = PreviewTaskState(rawValue: name),
            let line = integer(body["line"], in: 0...maxLine)
        else { return nil }
        guard let path = body["path"] else { return .init(state: state, target: .line(line)) }
        guard let path = path as? String, isVaultRelativePath(path),
            let source = text(body["source"] ?? "", maxLength: maxSourceLength)
        else { return nil }
        return .init(state: state, target: .viewTask(path: path, line: line, source: source))
    }

    private static func menuLink(_ body: [String: Any]) -> PreviewMenuLink? {
        if let address = body["url"] as? String { return openableURL(address).map(PreviewMenuLink.web) }
        guard case .openNote(let path, let target, let fragment)? = openNote(body), !target.isEmpty else { return nil }
        var atLine: Int?
        if let line = body["atLine"] {
            guard let line = integer(line, in: 0...maxLine) else { return nil }
            atLine = line
        }
        return .note(path: path, target: target, fragment: fragment, atLine: atLine)
    }

    /// An image of the page: from the vault (`note62://vault/…`) or from the web.
    static func imageURL(_ text: String) -> URL? {
        guard text.utf16.count <= maxURLLength,
            !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }),
            let url = URL(string: text), let scheme = url.scheme?.lowercased(), !(url.host ?? "").isEmpty
        else { return nil }
        switch scheme {
        case "http", "https": return url
        case PreviewSchemeHandler.scheme: return url.host == "vault" ? url : nil
        default: return nil
        }
    }

    // MARK: fields

    private static func stamp(_ body: [String: Any]) -> DocumentStamp? {
        guard let revision = integer(body["rev"], in: 0...Int.max), let note = body["note"] as? String,
            note.utf16.count <= maxPathLength
        else { return nil }
        return DocumentStamp(revision: revision, note: note)
    }

    private static func openNote(_ body: [String: Any]) -> BridgeMessage? {
        let path: String?
        switch body["path"] {
        case nil, is NSNull:
            path = nil
        case let value as String:
            guard isVaultRelativePath(value) else { return nil }
            path = value
        default:
            return nil
        }
        guard let target = text(body["target"], maxLength: maxTextLength) else { return nil }
        let fragment = text(body["fragment"] ?? "", maxLength: maxTextLength)
        guard let fragment else { return nil }
        return .openNote(path: path, target: target, fragment: fragment)
    }

    /// A whole number in `range`. Booleans are NSNumbers too and are not accepted.
    static func integer(_ value: Any?, in range: ClosedRange<Int>) -> Int? {
        guard let number = value as? NSNumber, let double = finiteNumber(number), double == double.rounded(),
            let int = Int(exactly: double), range.contains(int)
        else { return nil }
        return int
    }

    private static func finiteNumber(_ number: NSNumber) -> Double? {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func text(_ value: Any?, maxLength: Int) -> String? {
        guard let string = value as? String, string.utf16.count <= maxLength, !string.contains("\u{0}") else {
            return nil
        }
        return string
    }

    /// A path inside the vault: relative, no `.` or `..` component, no backslash, no control characters.
    static func isVaultRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf16.count <= maxPathLength, !path.hasPrefix("/"), !path.contains("\\") else {
            return false
        }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    /// A web or mail link; anything else a forged message could carry (file:, note62:, javascript:, app schemes)
    /// is dropped.
    static func openableURL(_ text: String) -> URL? {
        guard text.utf16.count <= maxURLLength,
            !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }),
            let url = URL(string: text), let scheme = url.scheme?.lowercased(), openableSchemes.contains(scheme)
        else { return nil }
        if scheme != "mailto" && (url.host ?? "").isEmpty { return nil }
        return url
    }
}
