import Foundation
import MarkdownKit
import VaultKit

/// The preview of a JSON or YAML file (#832): a collapsible, colored tree; a file that cannot be read gets a strip
/// "Error on line N: …" above its source (shown as a block of code, like before).
enum DataPreview {
    static let labels = DataTreeLabels(
        syntaxError: { line, message in String(localized: "Error on line \(line): \(message)") },
        more: { count in String(localized: "… and \(count) more") },
        document: { number in String(localized: "Document \(number)") })

    /// What the page of the preview gets for the text of a data file.
    static func markdown(for text: String, language: DataFile) -> String {
        if let cached = cache.value(for: text, language: language) { return cached }
        let result = build(text, language: language)
        cache.store(result, for: text, language: language)
        return result
    }

    /// The error of a JSON text, `nil` when it can be read (YAML is not checked here).
    static func jsonError(in text: String) -> DataSyntaxError? {
        do {
            _ = try DataTree.parseJSON(text)
            return nil
        } catch let error as DataSyntaxError {
            return error
        } catch {
            return DataSyntaxError(line: 1, message: error.localizedDescription)
        }
    }

    private static func build(_ text: String, language: DataFile) -> String {
        let source = language.previewMarkdown(for: text)
        guard text.utf8.count <= DataTreeHTML.maxBytes else { return source }
        do {
            switch language {
            case .json:
                return DataTreeHTML.tree(of: try DataTree.parseJSON(text), labels: labels)
            case .yaml:
                let documents = try DataTree.parseYAML(text)
                return documents.isEmpty ? source : DataTreeHTML.documents(documents, labels: labels)
            }
        } catch let error as DataSyntaxError {
            return DataTreeHTML.errorStrip(error, labels: labels) + "\n\n" + source
        } catch {
            return source
        }
    }

    /// The last result: the property that holds the preview is read on every change of the note, and the file is
    /// not read again while its text stays the same.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private struct Entry {
            let text: String
            let language: DataFile
            let result: String
        }

        private var entry: Entry?

        func value(for text: String, language: DataFile) -> String? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry, entry.language == language, entry.text == text else { return nil }
            return entry.result
        }

        func store(_ result: String, for text: String, language: DataFile) {
            lock.lock()
            defer { lock.unlock() }
            entry = Entry(text: text, language: language, result: result)
        }
    }

    private static let cache = Cache()
}
