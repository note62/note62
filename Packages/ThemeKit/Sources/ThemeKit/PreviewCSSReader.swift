import Foundation

/// Why the `preview.css` of a theme is not used (docs/14): the CSS of a theme uses only what is in its package.
public struct PreviewCSSProblem: Error, Sendable, Equatable {
    public enum Reason: Error, Sendable, Equatable {
        case importRule
        /// An address that is no `data:` of an image or a font and no `#fragment`.
        case address(String)
        /// What the reader does not know counts as not allowed.
        case notUnderstood(String)
    }

    /// The line in `preview.css`, from 1.
    public var line: Int
    public var reason: Reason

    /// The message in the first of `languages` the package is translated into, otherwise English.
    public func localizedDescription(languages: [String] = Locale.preferredLanguages) -> String {
        ThemeText.formatted(key, arguments, languages: languages)
    }

    var key: String {
        switch reason {
        case .importRule: "css.problem.import"
        case .address: "css.problem.address"
        case .notUnderstood: "css.problem.notUnderstood"
        }
    }

    var arguments: [String] {
        switch reason {
        case .importRule: ["\(line)"]
        case .address(let text), .notUnderstood(let text): ["\(line)", quoted(text)]
        }
    }
}

extension LoadedTheme {
    /// That the theme is used without its `preview.css`, `nil` when nothing is wrong with it.
    public func previewCSSNotice(languages: [String] = Locale.preferredLanguages) -> String? {
        guard previewCSSProblem != nil else { return nil }
        return String(format: ThemeText.lookup("css.ignored", languages: languages), quoted(theme.name))
    }
}

/// Reads the CSS of a theme as the tokenizer of a browser does (<https://www.w3.org/TR/css-syntax-3/#tokenization>) and
/// finds the first thing that could name a file outside the package. It works on tokens, so an escape, a comment, upper
/// case or a missing quote changes nothing. It says yes only to what it knows.
struct PreviewCSSReader {
    private typealias Reason = PreviewCSSProblem.Reason
    private enum Opener: Equatable {
        case function(String)
        case parenthesis, square, curly

        var isRound: Bool { self != .square && self != .curly }

        var name: String {
            if case .function(let name) = self { name } else { "" }
        }
    }

    /// The most brackets inside each other. Every token looks at the ones around it, so without a limit a small file
    /// could keep the app busy for minutes.
    static let maxDepth = 100

    private let text: [Unicode.Scalar]
    private var position = 0
    /// The brackets around the current token.
    private var open: [Opener] = []

    static func problem(in css: String) -> PreviewCSSProblem? {
        var reader = PreviewCSSReader(css)
        do {
            try reader.read()
            return nil
        } catch {
            let line = 1 + reader.text[..<min(reader.position, reader.text.count)].count(where: { $0 == "\n" })
            return PreviewCSSProblem(line: line, reason: error)
        }
    }

    private init(_ css: String) {
        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(css.utf8.count)
        var afterReturn = false
        for scalar in css.unicodeScalars {
            switch scalar {
            case "\n" where afterReturn: break
            case "\r", "\u{C}": scalars.append("\n")
            case "\0": scalars.append("\u{FFFD}")
            default: scalars.append(scalar)
            }
            afterReturn = scalar == "\r"
        }
        text = scalars
    }

    // MARK: Tokens

    private mutating func read() throws(Reason) {
        while let character = peek() {
            switch character {
            case "/" where peek(1) == "*": try skipComment()
            case "\"", "'":
                let string = try readString()
                try check(string: string)
            case "#":
                position += 1
                if let next = peek(), Self.isName(next) || isEscape(at: position) { _ = try readName() }
            case "@":
                position += 1
                if startsName(at: position) {
                    let name = try readName()
                    try check(rule: name)
                }
            case "(", "[", "{", ")", "]", "}": try readBracket(character)
            default:
                try readOther(character)
            }
        }
        // At the end of the file the page goes on with other CSS, which must not end up inside.
        if let function = open.last(where: { $0.isRound }) { throw .notUnderstood(function.name + "(") }
    }

    private mutating func readBracket(_ bracket: Unicode.Scalar) throws(Reason) {
        switch bracket {
        case "(": try push(.parenthesis)
        case "[": try push(.square)
        case "{": try push(.curly)
        case ")": try close(.parenthesis)
        case "]": try close(.square)
        default: try close(.curly)
        }
    }

    private mutating func readOther(_ character: Unicode.Scalar) throws(Reason) {
        if startsNumber(at: position) {
            try readNumber()
        } else if startsName(at: position) {
            try readWord()
        } else if character == "\\" || character.value >= 0x80 {
            // Older and newer engines do not agree on what such a character does to the word beside it.
            throw .notUnderstood(String(character))
        } else {
            position += 1
        }
    }

    private mutating func push(_ opener: Opener) throws(Reason) {
        guard open.count < Self.maxDepth else {
            throw .notUnderstood(opener == .square ? "[" : opener == .curly ? "{" : opener.name + "(")
        }
        open.append(opener)
        position += 1
    }

    private mutating func close(_ kind: Opener) throws(Reason) {
        if let last = open.last, last == kind || (kind == .parenthesis && last.isRound) {
            open.removeLast()
        } else if open.contains(where: \.isRound) {
            throw .notUnderstood(kind == .parenthesis ? ")" : kind == .square ? "]" : "}")
        }
        position += 1
    }

    /// A word, a function or the old token of a range of characters.
    private mutating func readWord() throws(Reason) {
        if peek() == "u" || peek() == "U", peek(1) == "+", let next = peek(2), Self.isHex(next) || next == "?" {
            // `U+4??` is one token for some engines and three for others; that matters when a function follows.
            position += 2
            while let next = peek(), Self.isName(next) || next == "?" { position += 1 }
            if peek() == "(" || peek() == "\\" { throw .notUnderstood("U+") }
            return
        }
        let name = Self.lowercased(try readName())
        guard peek() == "(" else {
            // `attr(name url)` makes an address of an attribute of the note.
            if name == "url", open.last == .function("attr") { throw .notUnderstood("attr(") }
            return
        }
        try check(function: name)
        if name == "url" || name == "src" {
            position += 1
            try readAddress(allowsUnquoted: name == "url")
        } else {
            try push(.function(name))
        }
    }

    /// What is in `url(…)` or `src(…)`: one address and nothing else.
    private mutating func readAddress(allowsUnquoted: Bool) throws(Reason) {
        skipWhitespace()
        if allowsUnquoted, peek() != "\"", peek() != "'" {
            let address = try readUnquotedAddress()
            return try check(address: address)
        }
        try skipCommentsAndWhitespace()
        guard peek() == "\"" || peek() == "'" else { throw .notUnderstood(allowsUnquoted ? "url(" : "src(") }
        let address = try readString()
        try check(address: address)
        try skipCommentsAndWhitespace()
        guard peek() == ")" else { throw .notUnderstood(allowsUnquoted ? "url(" : "src(") }
        position += 1
    }

    private mutating func readUnquotedAddress() throws(Reason) -> String {
        var address = String.UnicodeScalarView()
        while let character = peek() {
            switch character {
            case ")":
                position += 1
                return String(address)
            case " ", "\t", "\n":
                skipWhitespace()
                guard peek() == ")" else { throw .notUnderstood("url(") }
            case "\\" where isEscape(at: position): address.append(try readEscape())
            case "\"", "'", "(", "\\", "\u{0}"..."\u{1F}", "\u{7F}": throw .notUnderstood("url(")
            default:
                address.append(character)
                position += 1
            }
        }
        throw .notUnderstood("url(")
    }

    private mutating func readString() throws(Reason) -> String {
        let quote = peek()
        position += 1
        var content = String.UnicodeScalarView()
        while let character = peek() {
            if character == quote {
                position += 1
                return String(content)
            }
            if character == "\n" { break }
            if character == "\\", peek(1) == "\n" {
                position += 2
            } else if character == "\\" {
                content.append(try readEscape())
            } else {
                content.append(character)
                position += 1
            }
        }
        throw .notUnderstood("\"" + String(content))
    }

    private mutating func readName() throws(Reason) -> String {
        var name = String.UnicodeScalarView()
        while let character = peek() {
            if Self.isName(character) {
                name.append(character)
                position += 1
            } else if isEscape(at: position) {
                name.append(try readEscape())
            } else {
                break
            }
        }
        return String(name)
    }

    private mutating func readEscape() throws(Reason) -> Unicode.Scalar {
        position += 1
        guard let first = peek() else { throw .notUnderstood("\\") }
        guard Self.isHex(first) else {
            position += 1
            return first
        }
        var digits = ""
        while digits.count < 6, let digit = peek(), Self.isHex(digit) {
            digits.unicodeScalars.append(digit)
            position += 1
        }
        if let space = peek(), Self.isWhitespace(space) { position += 1 }
        guard let value = UInt32(digits, radix: 16), value != 0, let scalar = Unicode.Scalar(value) else {
            return "\u{FFFD}"
        }
        return scalar
    }

    /// A number with its unit: the `url` of `1url(` is a unit, not a function.
    private mutating func readNumber() throws(Reason) {
        if peek() == "+" || peek() == "-" { position += 1 }
        skipDigits()
        if peek() == ".", let next = peek(1), Self.isDigit(next) {
            position += 1
            skipDigits()
        }
        if peek() == "e" || peek() == "E" {
            let sign = peek(1) == "+" || peek(1) == "-" ? 1 : 0
            if let next = peek(1 + sign), Self.isDigit(next) {
                position += 1 + sign
                skipDigits()
            }
        }
        if startsName(at: position) { _ = try readName() }
    }

    private mutating func skipDigits() {
        while let digit = peek(), Self.isDigit(digit) { position += 1 }
    }

    private mutating func skipWhitespace() {
        while let space = peek(), Self.isWhitespace(space) { position += 1 }
    }

    private mutating func skipCommentsAndWhitespace() throws(Reason) {
        skipWhitespace()
        while peek() == "/", peek(1) == "*" {
            try skipComment()
            skipWhitespace()
        }
    }

    private mutating func skipComment() throws(Reason) {
        var end = position + 2
        while end + 1 < text.count {
            if text[end] == "*", text[end + 1] == "/" {
                position = end + 2
                return
            }
            end += 1
        }
        throw .notUnderstood("/*")
    }

    // MARK: Rules

    /// The rules at the top of a block. An unknown one could load something.
    private static let rules: Set<String> = [
        "media", "supports", "font-face", "font-feature-values", "font-palette-values", "keyframes", "page", "layer",
        "container", "property", "counter-style", "starting-style", "scope", "charset", "position-try",
        "view-transition", "stylistic", "styleset", "character-variant", "swash", "ornaments", "annotation",
        "top-left-corner", "top-left", "top-center", "top-right", "top-right-corner", "bottom-left-corner",
        "bottom-left", "bottom-center", "bottom-right", "bottom-right-corner", "left-top", "left-middle",
        "left-bottom", "right-top", "right-middle", "right-bottom",
    ]
    /// The functions that take an address as a plain string, or an image that has one.
    private static let images: Set<String> = ["image-set", "image", "cross-fade", "element"]
    /// What may be in them. A variable or an attribute may not: its value could be an address.
    private static let insideImages: Set<String> = [
        "type", "calc", "min", "max", "clamp", "rgb", "rgba", "hsl", "hsla", "hwb", "lab", "lch", "oklab", "oklch",
        "color", "color-mix", "light-dark", "url", "src",
    ]
    /// The functions in which a string is a text, a name or a shape.
    private static let texts: Set<String> = [
        "attr", "counter", "counters", "format", "type", "tech", "local", "var", "env", "symbols", "path", "style",
        "lang", "is", "where", "not", "has", "matches", "any", "host", "host-context", "slotted", "nth-child",
        "nth-last-child", "selector",
    ]

    private func check(rule written: String) throws(Reason) {
        let name = Self.lowercased(written)
        if name == "import" { throw .importRule }
        if !Self.rules.contains(Self.withoutPrefix(name)) { throw .notUnderstood("@" + written) }
    }

    private func check(function name: String) throws(Reason) {
        let plain = Self.withoutPrefix(name)
        // A function of the author (`--name()`) can return anything.
        if name.hasPrefix("--") { throw .notUnderstood(name + "(") }
        if open.contains(.function("attr")) { throw .notUnderstood("attr(") }
        if isInImage, !Self.insideImages.contains(plain), !Self.images.contains(plain), !plain.hasSuffix("-gradient") {
            throw .notUnderstood(name + "(")
        }
    }

    private var isInImage: Bool { open.contains { Self.images.contains(Self.withoutPrefix($0.name)) } }

    private func check(string: String) throws(Reason) {
        if isInImage {
            if open.last != .function("type") { try check(address: string) }
            return
        }
        for opener in open.reversed() {
            switch opener {
            case .parenthesis: continue
            case .square, .curly: return
            case .function(let name):
                if !Self.texts.contains(Self.withoutPrefix(name)) { try check(address: string) }
                return
            }
        }
    }

    private func check(address: String) throws(Reason) {
        if address.hasPrefix("#") { return }
        let lower = Self.lowercased(address)
        guard lower.hasPrefix("data:"), let comma = lower.firstIndex(of: ",") else { throw .address(address) }
        let head = lower[..<comma].dropFirst("data:".count)
        let type = head.prefix { $0 != ";" }
        let isFont =
            type.hasPrefix("font/") || type.hasPrefix("application/font-") || type.hasPrefix("application/x-font-")
            || type == "application/vnd.ms-fontobject"
        guard type.hasPrefix("image/") || isFont else { throw .address(address) }
    }

    // MARK: Characters

    private func peek(_ offset: Int = 0) -> Unicode.Scalar? {
        let index = position + offset
        return index < text.count ? text[index] : nil
    }

    private func character(at index: Int) -> Unicode.Scalar? { index < text.count ? text[index] : nil }

    private func isEscape(at index: Int) -> Bool {
        character(at: index) == "\\" && character(at: index + 1) != "\n"
    }

    private func startsName(at index: Int) -> Bool {
        guard let first = character(at: index) else { return false }
        if first == "-" {
            guard let second = character(at: index + 1) else { return false }
            return second == "-" || Self.isNameStart(second) || isEscape(at: index + 1)
        }
        return Self.isNameStart(first) || isEscape(at: index)
    }

    private func startsNumber(at index: Int) -> Bool {
        var index = index
        if let sign = character(at: index), sign == "+" || sign == "-" { index += 1 }
        if character(at: index) == "." { index += 1 }
        return character(at: index).map(Self.isDigit) ?? false
    }

    private static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\n"
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }

    private static func isHex(_ scalar: Unicode.Scalar) -> Bool {
        isDigit(scalar) || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
    }

    private static func isName(_ scalar: Unicode.Scalar) -> Bool {
        isNameStart(scalar) || isDigit(scalar) || scalar == "-"
    }

    /// The characters every engine takes as a part of a name.
    private static func isNameStart(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0x5F, 0xB7, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x37D, 0x37F...0x1FFF, 0x200C,
            0x200D, 0x203F, 0x2040, 0x2070...0x218F, 0x2C00...0x2FEF, 0x3001...0xD7FF, 0xF900...0xFDCF,
            0xFDF0...0xFFFD, 0x10000...0x10FFFF:
            true
        default: false
        }
    }

    /// Only the letters of ASCII, like the names of CSS.
    private static func lowercased(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let isUpper = ("A"..."Z").contains(scalar)
            result.append(isUpper ? Unicode.Scalar(UInt8(scalar.value) + 0x20) : scalar)
        }
        return String(result)
    }

    /// `image-set` for `-webkit-image-set`.
    private static func withoutPrefix(_ name: String) -> String {
        guard name.hasPrefix("-"), !name.hasPrefix("--"), let end = name.dropFirst().firstIndex(of: "-") else {
            return name
        }
        return String(name[name.index(after: end)...])
    }
}
