import Foundation
import IndexKit
import MarkdownKit
import VaultKit

// The tag tools of part 4 of #681 (docs/08): a tag put on a note or taken off it (`add_tag`, `remove_tag`) and a tag
// renamed in the whole vault (`rename_tag`). A tag is `#name` in the text (not in code or in comments) or an entry of
// the `tags` property of the frontmatter; both places are read and changed, the rest of the note stays as it is.
//
// | Tool | Does |
// | --- | --- |
// | `add_tag` | puts a tag in the `tags` property of the frontmatter (nothing happens when the note has it already) |
// | `remove_tag` | removes the tag from the frontmatter and from the text of the note (not its subtags) |
// | `rename_tag` | renames a tag and its subtags in every note of the vault and says how many notes changed |

private let tagProperty: JSONValue = [
    "type": "string", "description": "The tag with or without '#', e.g. 'project/alpha'.", "minLength": 1,
]

func addTagTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "add_tag", title: "Add a tag to a note",
        description:
            "Adds a tag to a note: it is put in the 'tags' property of the frontmatter (a note without frontmatter "
            + "gets one). Nothing changes when the note has the tag already, in the frontmatter or in the text. The "
            + "earlier text stays in the version history. Not possible for locked notes and in protected folders.",
        inputSchema: objectSchema(["path": pathProperty, "tag": tagProperty], required: ["path", "tag"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "add_tag", arguments) {
            try arguments.requireOnly(["path", "tag"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            let tag = try tagName(try arguments.requiredString("tag"))
            return try await writer.modify(tool: "add_tag", path: path) { current in
                try tagAdded(current, tag)
            }
        }
    }
}

func removeTagTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "remove_tag", title: "Remove a tag from a note",
        description:
            "Removes a tag from a note: from the 'tags' property of the frontmatter and every '#tag' in the text. "
            + "Only this tag goes, not its subtags ('project' does not remove 'project/alpha'). Nothing changes when "
            + "the note does not have the tag. The earlier text stays in the version history.",
        inputSchema: objectSchema(["path": pathProperty, "tag": tagProperty], required: ["path", "tag"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "remove_tag", arguments) {
            try arguments.requireOnly(["path", "tag"])
            let path = try writer.policy.notePath(try arguments.requiredString("path"))
            let key = try tagName(try arguments.requiredString("tag")).lowercased()
            return try await writer.modify(tool: "remove_tag", path: path) { current in
                guard let change = try retagged(current, { $0.lowercased() == key ? .remove : .keep }) else {
                    return nil
                }
                return NoteChange(text: change.text, summary: "removed the tag (\(change.count) place(s))")
            }
        }
    }
}

func renameTagTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "rename_tag", title: "Rename a tag in the whole vault",
        description:
            "Renames a tag in every note of the vault, in the frontmatter and in the text; its subtags are renamed "
            + "with it ('project' to 'work' also makes 'project/alpha' 'work/alpha'). When the new tag exists already "
            + "the two become one. The result says how many notes changed ('changedNotes'); the old text of each of "
            + "them stays in the version history. Notes that agents cannot change (locked, in protected or excluded "
            + "folders) are left as they are and are not counted.",
        inputSchema: objectSchema(["from": tagProperty, "to": tagProperty], required: ["from", "to"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "rename_tag", arguments, pathKey: "from", destinationKey: "to") {
            try arguments.requireOnly(["from", "to"])
            let old = try tagName(try arguments.requiredString("from"), role: "'from'")
            let new = try tagName(try arguments.requiredString("to"), role: "'to'")
            if old == new { throw ToolError("'from' and 'to' are the same tag.") }
            return try await writer.renameTag(from: old, to: new)
        }
    }
}

// MARK: - Names

/// A tag name as the caller gave it: without `#`, in NFC, letters, digits, `- _ /` only, starting with a letter, no empty
/// part. A name that would read as a color (`#fff`) is not a tag in the text.
func tagName(_ argument: String, role: String = "'tag'") throws -> String {
    var name = argument.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.hasPrefix("#") { name.removeFirst() }
    name = name.precomposedStringWithCanonicalMapping
    let scalars = Array(name.unicodeScalars)
    let allowed = scalars.allSatisfy { scalar in
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber: return true
        default: return scalar.properties.isAlphabetic || scalar == "-" || scalar == "_" || scalar == "/"
        }
    }
    guard let first = scalars.first, first.properties.isAlphabetic, allowed, !name.hasSuffix("/"),
        !name.contains("//"), name.utf8.count <= 200
    else {
        throw ToolError(
            "Invalid \(role): a tag starts with a letter and has only letters, digits, '-', '_' and '/' "
                + "(e.g. 'project/alpha').")
    }
    if looksLikeColor(name) { throw ToolError("Invalid \(role): '#\(name)' would read as a color, not as a tag.") }
    return name
}

private func looksLikeColor(_ name: String) -> Bool {
    guard [3, 4, 6, 8].contains(name.unicodeScalars.count) else { return false }
    var hasDigit = false
    for scalar in name.unicodeScalars {
        switch scalar.value {
        case 48...57: hasDigit = true
        case 65...70, 97...102: break
        default: return false
        }
    }
    return hasDigit
}

// MARK: - Changing the text

enum TagAction {
    case keep
    case replace(String)
    case remove
}

struct RetaggedNote {
    var text: String
    var count: Int
}

/// The words of the `tags` property of the frontmatter (`#` in front of a word dropped), in the order they are written.
private func frontmatterTagWords(_ document: MarkdownDocument) throws -> [String] {
    guard let frontmatter = document.frontmatter else { return [] }
    if frontmatter.error != nil {
        throw ToolError("The frontmatter of this note is not valid YAML. Fix it with edit_note first.")
    }
    guard let value = frontmatter["tags"] else { return [] }
    var words: [String] = []
    for element in value.elements {
        guard let text = element.scalarText else {
            throw ToolError("The 'tags' property of this note has a nested value; edit it with edit_note.")
        }
        for word in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            var name = Substring(word)
            if name.hasPrefix("#") { name = name.dropFirst() }
            if !name.isEmpty { words.append(String(name).precomposedStringWithCanonicalMapping) }
        }
    }
    return words
}

private func isTag(_ word: String) -> Bool { word.unicodeScalars.first?.properties.isAlphabetic == true }

private func setTags(_ words: [String], in text: String) throws -> String {
    if words.isEmpty { return try settingProperties(in: text, set: [], remove: ["tags"]).text }
    let lines = try propertyLines(key: "tags", value: .array(words.map { .string($0) }))
    return try settingProperties(in: text, set: [("tags", lines)], remove: []).text
}

/// `current` with every tag (in the text and in the frontmatter) changed as `decide` says, or nil when nothing changes.
/// A tag removed from the text takes one of the spaces around it with it.
func retagged(_ current: String, _ decide: (String) -> TagAction) throws -> RetaggedNote? {
    let document = MarkdownDocument(current)
    let words = try frontmatterTagWords(document)
    var units = Array(current.utf16)
    var count = 0
    for tag in document.tags.sorted(by: { $0.location.range.lowerBound > $1.location.range.lowerBound }) {
        var range = tag.location.range
        guard range.lowerBound >= 0, range.upperBound <= units.count else { continue }
        switch decide(tag.name) {
        case .keep:
            continue
        case .replace(let name):
            units.replaceSubrange(range, with: Array(("#" + name).utf16))
        case .remove:
            let isBlank: (UInt16?) -> Bool = { $0 == nil || $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
            let before = range.lowerBound > 0 ? units[range.lowerBound - 1] : nil
            let after = range.upperBound < units.count ? units[range.upperBound] : nil
            let closing: Set<UInt16> = [0x2C, 0x2E, 0x3B, 0x3A, 0x21, 0x3F, 0x29]  // , . ; : ! ? )
            if before == 0x20, isBlank(after) || after.map(closing.contains) == true {
                range = (range.lowerBound - 1)..<range.upperBound
            } else if after == 0x20, isBlank(before) {
                range = range.lowerBound..<(range.upperBound + 1)
            }
            units.removeSubrange(range)
        }
        count += 1
    }
    var text = String(decoding: units, as: UTF16.self)
    var rewritten: [String] = []
    var seen = Set<String>()
    var frontmatterChanges = 0
    for word in words {
        guard isTag(word) else {
            rewritten.append(word)
            continue
        }
        var name = word
        switch decide(word) {
        case .keep: break
        case .replace(let new):
            name = new
            frontmatterChanges += 1
        case .remove:
            frontmatterChanges += 1
            continue
        }
        if seen.insert(name.lowercased()).inserted {
            rewritten.append(name)
        } else {
            frontmatterChanges += 1
        }
    }
    if frontmatterChanges > 0 {
        text = try setTags(rewritten, in: text)
        count += frontmatterChanges
    }
    return count == 0 || text == current ? nil : RetaggedNote(text: text, count: count)
}

/// `current` with the tag in its `tags` property; unchanged when the note has the tag already.
func tagAdded(_ current: String, _ name: String) throws -> NoteChange {
    let document = MarkdownDocument(current)
    let words = try frontmatterTagWords(document)
    let key = name.lowercased()
    let has = document.tags.contains { $0.name.lowercased() == key } || words.contains { $0.lowercased() == key }
    if has { return NoteChange(text: current, summary: "the note has the tag already") }
    let text = try setTags(words + [name], in: current)
    return NoteChange(text: text, summary: "added the tag #\(name)")
}

/// What happens to a tag when `old` is renamed to `new`: the tag itself and its subtags change, the rest stays.
func renamedTag(_ name: String, from old: String, to new: String) -> TagAction {
    let oldKey = old.lowercased()
    let key = name.lowercased()
    if key == oldKey { return .replace(new) }
    guard key.hasPrefix(oldKey + "/") else { return .keep }
    let rest = name.count == key.count ? String(name.dropFirst(oldKey.count)) : String(key.dropFirst(oldKey.count))
    return .replace(new + rest)
}

extension NoteWriter {
    /// Renames the tag in every note that has it. Each note is changed like any other write (history first, only when
    /// it is still what was read); a note that cannot be changed is skipped and listed.
    func renameTag(from old: String, to new: String) async throws -> WriteDone {
        try await requireEverythingSaved()
        let notes = configuration.notes
        _ = try await VaultIndexer(vault: notes.vault, index: notes.index).sync()
        let found = try await notes.index.notes(taggedWith: old, includeSubtags: true).map(\.path)
        let paths = found.filter { access.canReveal($0) && (try? policy.allowed($0, writing: false)) != nil }
        guard paths.count <= configuration.maxRewrittenNotes else {
            throw ToolError(
                "This tag is in \(paths.count) notes (the limit of one call is \(configuration.maxRewrittenNotes)). "
                    + "Nothing was renamed. Ask the owner to rename it in the app.")
        }
        // All or nothing for what the host refuses: asked before the first note changes.
        for path in paths { try policy.allowed(path) }
        await configuration.settle?(paths)
        let decide: (String) -> TagAction = { renamedTag($0, from: old, to: new) }
        var applied = 0
        var versions: [String] = []
        var proposals: [String] = []
        var skipped: [String] = []
        for path in paths {
            try Task.checkCancellation()
            do {
                let done = try await modify(tool: "rename_tag", path: path, protecting: versions) { current in
                    guard let change = try retagged(current, decide) else { return nil }
                    return NoteChange(text: change.text, summary: "renamed the tag (\(change.count) place(s))")
                }
                switch done.outcome {
                case .applied:
                    applied += 1
                    if let version = done.version { versions.append(version) }
                case .proposed:
                    applied += 1
                    if let proposal = done.proposal { proposals.append(proposal) }
                default: break
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                skipped.append(path)
            }
        }
        var summary = "renamed #\(old) to #\(new) in \(applied) note(s)"
        if !skipped.isEmpty { summary += ", \(skipped.count) note(s) could not be changed" }
        var extra: [String: JSONValue] = ["changedNotes": .int(applied), "skippedNotes": .int(skipped.count)]
        if !skipped.isEmpty { extra["skipped"] = .array(skipped.prefix(20).map { .string($0) }) }
        if !versions.isEmpty { extra["versions"] = .array(versions.map { .string($0) }) }
        if !proposals.isEmpty { extra["proposals"] = .array(proposals.map { .string($0) }) }
        var done = WriteDone(
            outcome: applied == 0 ? .unchanged : (proposals.isEmpty ? .applied : .proposed), path: "#" + old,
            destination: "#" + new, summary: summary, extra: extra)
        done.version = versions.isEmpty ? nil : versions.joined(separator: ",")
        done.proposal = proposals.first
        return done
    }
}
