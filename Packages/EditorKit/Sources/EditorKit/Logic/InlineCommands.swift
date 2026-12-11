import Foundation

extension EditorCommands {
    private static func substring(_ text: NSString, _ location: Int, _ length: Int) -> String? {
        guard location >= 0, length >= 0, location + length <= text.length else { return nil }
        return text.substring(with: NSRange(location: location, length: length))
    }

    // MARK: ⌘B ⌘I ⌘⇧X ⌘⇧H

    static func wrap(_ marker: String, in text: NSString, selection: NSRange) -> TextEdit? {
        let width = (marker as NSString).length
        if selection.length == 0 {
            return TextEdit(
                range: selection, replacement: marker + marker,
                selection: NSRange(location: selection.location + width, length: 0))
        }
        let selected = text.substring(with: selection)
        let single = width == 1
        // The marker around the selection.
        let before = substring(text, selection.location - width, width)
        let after = substring(text, selection.location + selection.length, width)
        if before == marker && after == marker {
            let outsideBefore = substring(text, selection.location - width - 1, 1)
            let outsideAfter = substring(text, selection.location + selection.length + width, 1)
            if !single || (outsideBefore != marker && outsideAfter != marker) {
                return TextEdit(
                    range: NSRange(location: selection.location - width, length: selection.length + 2 * width),
                    replacement: selected,
                    selection: NSRange(location: selection.location - width, length: selection.length))
            }
        }
        // The marker inside the selection.
        let wrappedInside =
            selected.count >= 2 * marker.count && selected.hasPrefix(marker) && selected.hasSuffix(marker)
        if wrappedInside && (!single || (!selected.hasPrefix(marker + marker) && selected.count > 2)) {
            let inner = String(selected.dropFirst(marker.count).dropLast(marker.count))
            return TextEdit(
                range: selection, replacement: inner,
                selection: NSRange(location: selection.location, length: (inner as NSString).length))
        }
        return TextEdit(
            range: selection, replacement: marker + selected + marker,
            selection: NSRange(location: selection.location + width, length: selection.length))
    }

    // MARK: ⇧⌘K

    static func link(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        let selected = text.substring(with: selection)
        if selection.length > 0, let url = context.clipboardURL, !url.isEmpty {
            let replacement = "[\(selected)](\(url))"
            return TextEdit(
                range: selection, replacement: replacement,
                selection: NSRange(location: selection.location + (replacement as NSString).length, length: 0))
        }
        if selection.length > 0 {
            // The caret goes between the parentheses, ready for the URL.
            let width = (selected as NSString).length
            return TextEdit(
                range: selection, replacement: "[\(selected)]()",
                selection: NSRange(location: selection.location + width + 3, length: 0))
        }
        return TextEdit(
            range: selection, replacement: "[]()", selection: NSRange(location: selection.location + 1, length: 0))
    }

    // MARK: ⌘1 to ⌘6

    static func heading(_ level: Int, in text: NSString, selection: NSRange) -> TextEdit? {
        guard (1...6).contains(level) else { return nil }
        let parts = text.lineParts(at: selection.location)
        let line = text.substring(with: parts.content)
        let units = Array(line.utf16)
        var spaces = 0
        while spaces < units.count, spaces < 3, units[spaces] == 0x20 { spaces += 1 }
        var hashes = 0
        while spaces + hashes < units.count, units[spaces + hashes] == 0x23 { hashes += 1 }
        let isHeading = (1...6).contains(hashes) && (spaces + hashes == units.count || units[spaces + hashes] == 0x20)
        var oldMarker = spaces
        if isHeading {
            oldMarker = spaces + hashes
            if oldMarker < units.count { oldMarker += 1 }
        }
        let newMarker = isHeading && hashes == level ? "" : String(repeating: "#", count: level) + " "
        let replacement = Replacement(
            range: NSRange(location: parts.content.location, length: oldMarker), text: newMarker)
        return combined([replacement], in: text, selection: selection)
    }

    // MARK: ⌘/

    static func toggleComment(in text: NSString, selection: NSRange) -> TextEdit? {
        let target = selection.length > 0 ? selection : text.lineParts(at: selection.location).content
        let selected = text.substring(with: target)
        let leading = String(selected.prefix { $0 == " " || $0 == "\t" })
        let trimmed = selected.trimmingCharacters(in: .whitespaces)
        let replacement: String
        // How many characters of the line the toggle adds (or removes) in front of the text.
        var prefixDelta = 3
        if trimmed.count >= 4, trimmed.hasPrefix("%%"), trimmed.hasSuffix("%%") {
            var inner = String(trimmed.dropFirst(2).dropLast(2))
            prefixDelta = -2
            if inner.hasPrefix(" ") {
                inner.removeFirst()
                prefixDelta = -3
            }
            if inner.hasSuffix(" ") { inner.removeLast() }
            replacement = leading + inner
        } else {
            replacement = leading + "%% " + selected.dropFirst(leading.count) + " %%"
        }
        let length = (replacement as NSString).length
        if selection.length > 0 {
            return TextEdit(
                range: target, replacement: replacement, selection: NSRange(location: target.location, length: length))
        }
        let caret = min(target.location + length, max(target.location, selection.location + prefixDelta))
        return TextEdit(range: target, replacement: replacement, selection: NSRange(location: caret, length: 0))
    }
}
