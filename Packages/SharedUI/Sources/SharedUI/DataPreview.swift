import Foundation
import MarkdownKit
import VaultKit

extension DataSyntaxError {
    /// "Error on line N: reason", localized: the text of the strip above a file that cannot be read, and of the alert
    /// of Format JSON.
    public var localizedSummary: String { String(localized: "Error on line \(line): \(localizedReason)") }

    /// What is wrong, in the language of the app. The texts of the YAML library are English only.
    var localizedReason: String {
        switch reason {
        case .unexpectedEnd: String(localized: "Unexpected end of the file")
        case .trailingCharacters: String(localized: "Unexpected character after the end of the value")
        case .unexpectedCharacter(let character): String(localized: "Unexpected character “\(character)”")
        case .unknownValue(let word): String(localized: "Unknown value, expected “\(word)”")
        case .expectedKey: String(localized: "Expected a key in quotes")
        case .expectedColon: String(localized: "Expected “:” after the key")
        case .expectedCommaOr(let closing): String(localized: "Expected “,” or “\(closing)”")
        case .invalidNumber: String(localized: "Invalid number")
        case .controlCharacterInString: String(localized: "A line break or control character inside a string")
        case .unterminatedString: String(localized: "Unterminated string")
        case .invalidEscape: String(localized: "Invalid escape sequence in a string")
        case .tooDeep: String(localized: "The value is nested too deeply")
        case .xmlNoRoot: String(localized: "The file has no root element")
        case .xmlDocumentEnd: String(localized: "The document ends too early or has content after the root element")
        case .xmlTagMismatch: String(localized: "The closing tag does not match the opening tag")
        case .xmlInvalid: String(localized: "The XML is not well formed")
        case .parser(let text): text
        }
    }
}

/// The preview of a JSON or YAML file (#832): a collapsible, colored tree; XML is shown as its colored source. A file
/// that cannot be read gets a strip "Error on line N: …" above its source (shown as a block of code, like before).
enum DataPreview {
    static let labels = DataTreeLabels(
        syntaxError: { $0.localizedSummary },
        more: { count in String(localized: "… and \(count) more") },
        document: { number in String(localized: "Document \(number)") })

    /// What the preview of a data file is made of.
    struct Result: Sendable {
        var markdown: String
        /// The lines of the preview in front of the source of the file (the strip of an error): the page counts its
        /// lines in the text of the preview, the editor in the file.
        var lineOffset: Int
    }

    /// What the page of the preview gets for the text of a data file.
    static func markdown(for text: String, language: DataFile) -> String {
        result(for: text, language: language).markdown
    }

    /// The preview line is `lineOffset` lines after the line of the file it shows.
    static func lineOffset(for text: String, language: DataFile) -> Int {
        result(for: text, language: language).lineOffset
    }

    private static func result(for text: String, language: DataFile) -> Result {
        if let cached = cache.value(for: text, language: language) { return cached }
        let built = build(text, language: language)
        cache.store(built, for: text, language: language)
        return built
    }

    /// The error of a JSON text, `nil` when it can be read (YAML is not checked here).
    static func jsonError(in text: String) -> DataSyntaxError? {
        do {
            _ = try DataTree.parseJSON(text)
            return nil
        } catch let error as DataSyntaxError {
            return error
        } catch {
            return DataSyntaxError(line: 1, reason: .parser(error.localizedDescription))
        }
    }

    private static func build(_ text: String, language: DataFile) -> Result {
        let breaks = text.utf8.reduce(into: 0) { count, byte in if byte == 0x0A { count += 1 } }
        let lineCount = breaks + (text.hasSuffix("\n") ? 0 : 1)
        // the page colors no blocks of code: XML is HTML of its own (a file that is too big stays a plain block)
        let isColored = language == .xml && text.utf8.count <= DataTreeHTML.maxBytes
        let source = Result(
            markdown: isColored ? DataXMLHTML.source(text, lineCount: lineCount) : language.previewMarkdown(for: text),
            lineOffset: 0)
        guard text.utf8.count <= DataTreeHTML.maxBytes else { return source }
        do {
            switch language {
            case .xml:
                guard let error = DataXML.syntaxError(in: text) else { return source }
                // the lines of the colored source are the lines of the file, the strip does not shift them
                return errorResult(error, source: source, offset: isColored ? 0 : 2)
            case .json:
                let value = try DataTree.parseJSON(text)
                let tree = DataTreeHTML.tree(of: value, lines: 0..<max(lineCount, 1), labels: labels)
                return Result(markdown: tree, lineOffset: 0)
            case .yaml:
                let documents = try DataTree.parseYAML(text)
                guard !documents.isEmpty else { return source }
                return Result(
                    markdown: DataTreeHTML.documents(documents, lineCount: lineCount, labels: labels), lineOffset: 0)
            }
        } catch let error as DataSyntaxError {
            return errorResult(error, source: source, offset: 2)
        } catch {
            return source
        }
    }

    /// The strip of the error and the blank line after it are two lines in front of a source block of code (offset 2).
    private static func errorResult(_ error: DataSyntaxError, source: Result, offset: Int) -> Result {
        Result(markdown: DataTreeHTML.errorStrip(error, labels: labels) + "\n\n" + source.markdown, lineOffset: offset)
    }

    /// The last result: the property that holds the preview is read on every change of the note, and the file is
    /// not read again while its text stays the same.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private struct Entry {
            let text: String
            let language: DataFile
            let result: Result
        }

        private var entry: Entry?

        func value(for text: String, language: DataFile) -> Result? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry, entry.language == language, entry.text == text else { return nil }
            return entry.result
        }

        func store(_ result: Result, for text: String, language: DataFile) {
            lock.lock()
            defer { lock.unlock() }
            entry = Entry(text: text, language: language, result: result)
        }
    }

    private static let cache = Cache()
}
