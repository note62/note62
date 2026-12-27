import EditorKit
import Foundation
import MarkdownKit
import VaultKit

/// "Insert Template" (docs/03, #1093): the text of the template goes over the selection, with the caret at
/// `{{cursor}}`, and the properties of the template are merged into those of the note: a property the note lacks is
/// added at the end, the items of a list (tags, aliases, CSS classes, any other list) go behind those of the note
/// without duplicates, and nothing else the note has is changed. Everything is one edit, so one step of undo takes
/// it back.
enum TemplateInsertion {
    static func edit(inserting template: RenderedTemplate, into note: String, selection: NSRange) -> TextEdit {
        let rendered = template.text as NSString
        let frontLength = frontmatterEnd(of: template.text)
        let rest = rendered.substring(from: frontLength) as NSString
        let newlines = CharacterSet.newlines
        var start = 0
        while start < rest.length, let scalar = Unicode.Scalar(rest.character(at: start)), newlines.contains(scalar) {
            start += 1
        }
        let content = rest.substring(from: start).trimmingCharacters(in: .newlines)
        let contentLength = (content as NSString).length
        let caret =
            template.cursorOffset
            .map { $0 - frontLength }
            .flatMap { $0 < 0 ? nil : min(max($0 - start, 0), contentLength) } ?? contentLength

        // The text never goes into the properties: a selection that starts there is moved behind them.
        let noteEnd = frontmatterEnd(of: note)
        let from = max(selection.location, noteEnd)
        let length = max(selection.location + selection.length - from, 0)
        let merged = addingProperties(of: template.text, to: mergingLists(of: template.text, into: note))
        let oldFront = (note as NSString).substring(to: noteEnd)
        let newFront = (merged as NSString).substring(
            to: (merged as NSString).length - ((note as NSString).length - noteEnd))
        // The edit starts where the properties differ, so what stays is not rewritten.
        let same = zip(oldFront, newFront).prefix { $0 == $1 }.reduce(0) { $0 + String($1.0).utf16.count }
        let changed = oldFront != newFront
        let location = changed ? same : from
        let written = changed ? (newFront as NSString).substring(from: same) : ""
        // The text of the note between its properties and the selection; `written` replaces the rest of them.
        let kept = changed ? noteEnd : from
        let between = (note as NSString).substring(with: NSRange(location: kept, length: from - kept))
        // A closing `---` that ends the note gets its line end, so the text does not run into it.
        let open = from == noteEnd && noteEnd > 0 && !content.isEmpty && !oldFront.hasSuffix("\n")
        let before = written + between + (open ? "\n" : "")
        return TextEdit(
            range: NSRange(location: location, length: from + length - location), replacement: before + content,
            selection: NSRange(location: location + before.utf16.count + caret, length: 0))
    }

    /// The UTF-16 offset behind the frontmatter; 0 without one.
    private static func frontmatterEnd(of text: String) -> Int {
        let end = MarkdownDocument(text).frontmatter?.location.range.upperBound ?? 0
        return min(end, (text as NSString).length)
    }

    /// `note` with the properties of the template it lacks, written as in the template, at the end of its
    /// properties. Unchanged when there is nothing to add or it cannot be added without touching what the note has
    /// (properties that are not valid YAML, a flow mapping).
    private static func addingProperties(of template: String, to note: String) -> String {
        let source = FrontmatterEditing.Layout(template)
        let target = FrontmatterEditing.Layout(note)
        guard let close = source.closing, !source.isInvalid, source.isSafeToEdit, !target.isInvalid,
            target.isSafeToEdit
        else { return note }
        let present = Set(target.entries.map(\.key))
        var lines: [String] = []
        var keys: [String] = []
        for (index, entry) in source.entries.enumerated()
        where isCopied(entry.key) && !present.contains(entry.key) {
            let next = index + 1 < source.entries.count ? source.entries[index + 1].line : close
            var block = Array(source.lines[entry.line..<next])
            while block.count > 1, block.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                block.removeLast()
            }
            lines += block.map { $0.trimmingCharacters(in: .newlines) + target.terminator }
            keys.append(entry.key)
        }
        guard !lines.isEmpty, target.closing != nil || !NoteIdentity.startsWithDamagedHeader(note) else { return note }
        var all = target.lines
        if let closing = target.closing {
            all.insert(contentsOf: lines, at: closing)
        } else {
            let fence = "---" + target.terminator
            all.insert(contentsOf: [fence] + lines + [fence], at: 0)
        }
        // Read back: what the note had reads the same, what was added reads as in the template.
        let result = all.joined()
        guard let frontmatter = MarkdownDocument(result).frontmatter, frontmatter.error == nil,
            frontmatter.entries.map(\.key) == target.entries.map(\.key) + keys,
            target.entries.allSatisfy({ describe(frontmatter[$0.key]) == describe($0.value) }),
            keys.allSatisfy({ key in
                describe(frontmatter[key]) == describe(source.entries.last { $0.key == key }?.value)
            })
        else { return note }
        return result
    }

    private static func isCopied(_ key: String) -> Bool { key != Frontmatter.noteIDKey && key != "folder" }

    // MARK: Lists

    /// The keys that are lists however they are written (`tags: a, b` is a list of two).
    private static let listKeys: Set<String> = ["tags", "aliases", "cssclasses"]

    /// `note` with the items of the lists of the template added behind the items of its own lists of the same key.
    /// A list that cannot be written without changing something else stays as it is.
    private static func mergingLists(of template: String, into note: String) -> String {
        var result = note
        let source = FrontmatterEditing.Layout(template)
        guard !source.isInvalid, source.isSafeToEdit else { return note }
        for theirs in source.entries where isCopied(theirs.key) {
            let target = FrontmatterEditing.Layout(result)
            guard !target.isInvalid, target.isSafeToEdit,
                let ours = target.entries.last(where: { $0.key == theirs.key }),
                listKeys.contains(theirs.key) || (isList(ours.value) && isList(theirs.value)),
                let mine = items(of: ours), let added = items(of: theirs)
            else { continue }
            var seen = Set(mine.map { identity($0, of: theirs.key) })
            let new = added.filter { seen.insert(identity($0, of: theirs.key)).inserted }
            let wanted = describe(.list(mine + new))
            guard !new.isEmpty, let edited = appending(new, to: theirs.key, mine: mine, in: result),
                let frontmatter = MarkdownDocument(edited).frontmatter, frontmatter.error == nil,
                frontmatter.entries.map(\.key) == target.entries.map(\.key),
                frontmatter.entries.allSatisfy({ entry in
                    entry.key == theirs.key
                        ? items(of: entry).map { describe(.list($0)) } == wanted
                        : describe(entry.value) == describe(target.entries.last { $0.key == entry.key }?.value)
                })
            else { continue }
            result = edited
        }
        return result
    }

    private static func isList(_ value: FrontmatterValue) -> Bool {
        if case .list = value { true } else { false }
    }

    /// The items as text; `nil` when one of them is a list or a mapping itself.
    private static func items(of entry: FrontmatterEntry) -> [FrontmatterValue]? {
        if case .string(let text) = entry.value, entry.key == "tags" || entry.key == "cssclasses" {
            return text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map { .string(String($0)) }
        }
        if case .map = entry.value { return nil }
        let elements = entry.value.elements
        return elements.allSatisfy { $0.scalarText != nil } ? elements : nil
    }

    /// What makes two items the same one: a tag is one tag with or without `#` and in any letter case; aliases and
    /// classes are their text; in any other list `1` and `"1"` are two items.
    private static func identity(_ value: FrontmatterValue, of key: String) -> String {
        guard listKeys.contains(key) else { return describe(value).precomposedStringWithCanonicalMapping }
        let item = value.scalarText ?? ""
        guard key == "tags" else { return item.precomposedStringWithCanonicalMapping }
        return (item.hasPrefix("#") ? String(item.dropFirst()) : item).precomposedStringWithCanonicalMapping
            .lowercased()
    }

    /// The note with `new` behind the items `mine` of `key`, in the way the list is written: further `- ` lines of a
    /// block list, further items of a `[…]` on one line; anything else is written anew as `[…]`.
    private static func appending(
        _ new: [FrontmatterValue], to key: String, mine: [FrontmatterValue], in note: String
    ) -> String? {
        let layout = FrontmatterEditing.Layout(note)
        guard case .found(let range, _) = layout.locate(key) else { return nil }
        var lines = layout.lines
        func written(inFlow: Bool) -> [String] {
            new.map { value in
                // A number, a boolean or a date is written as it is, so it stays one.
                guard case .string(let text) = value else { return value.scalarText ?? "" }
                return FrontmatterEditing.scalar(text, forceString: true, inFlow: inFlow)
            }
        }
        let last = lines[range.upperBound - 1]
        let content = last.trimmingCharacters(in: .whitespacesAndNewlines)
        if range.count > 1, content.hasPrefix("- ") {
            let indent = String(last.prefix { $0 == " " || $0 == "\t" })
            lines.insert(
                contentsOf: written(inFlow: false).map { indent + "- " + $0 + layout.terminator },
                at: range.upperBound)
            return lines.joined()
        }
        let open = content.firstIndex(of: "[")
        let inOneLine = range.count == 1 && !mine.isEmpty && open.map { content[..<$0].hasSuffix(": ") } == true
        if inOneLine, let close = lines[range.lowerBound].lastIndex(of: "]") {
            lines[range.lowerBound].insert(
                contentsOf: ", " + written(inFlow: true).joined(separator: ", "), at: close)
            return lines.joined()
        }
        // Written anew, every item would be a string: only lists of strings are.
        let strings = (mine + new).compactMap { if case .string(let text) = $0 { text } else { nil } }
        guard strings.count == mine.count + new.count else { return nil }
        return FrontmatterEditing.setting(.list(strings), for: key, in: note)
    }

    /// A value as text for the comparison (`.nan` equals itself here, unlike with `==`).
    private static func describe(_ value: FrontmatterValue?) -> String {
        switch value {
        case .none: ""
        case .list(let values): "[" + values.map { describe($0) }.joined(separator: ",") + "]"
        case .map(let map):
            "{" + map.keys.sorted().map { $0 + ":" + describe(map[$0]) }.joined(separator: ",") + "}"
        case .some(let other): String(reflecting: other)
        }
    }
}
