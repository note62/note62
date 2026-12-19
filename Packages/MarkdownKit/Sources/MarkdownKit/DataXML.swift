import Foundation

#if canImport(FoundationXML)
import FoundationXML  // XMLParser lives here on Linux
#endif

/// Checks the syntax of an XML file (docs/04, #832): the preview of XML is its colored source, and this tells whether
/// it is well formed and, when it is not, on which line the parser stopped.
public enum DataXML {
    /// The error of an XML text, `nil` when it is well formed. Entities and external DTDs are not loaded.
    public static func syntaxError(in text: String) -> DataSyntaxError? {
        if text.allSatisfy(\.isWhitespace) { return DataSyntaxError(line: 1, reason: .xmlNoRoot) }
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        let delegate = Delegate()
        parser.delegate = delegate
        // a parser may report an error through the delegate and still return true: both count
        let parsed = parser.parse()
        let failure = delegate.error ?? parser.parserError
        if parsed, failure == nil { return nil }
        let code = (failure as NSError?)?.code ?? 0
        // the parser has read the line of the error when it stops; a position of 0 is "before the first line"
        let line = delegate.error == nil ? parser.lineNumber : delegate.line
        return DataSyntaxError(line: max(line, 1), reason: reason(ofCode: code))
    }

    /// The codes of `XMLParser.ErrorCode` (libxml2) that get a text of their own; any other is "not well formed".
    static func reason(ofCode code: Int) -> DataSyntaxError.Reason {
        switch code {
        case 4: .xmlNoRoot
        // libxml2 gives one code to a document that ends early and to content after the root element
        case 5: .xmlDocumentEnd
        case 73, 76: .xmlTagMismatch
        default: .xmlInvalid
        }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var error: Error?
        var line = 1

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            error = parseError
            line = parser.lineNumber
        }

        func parser(_ parser: XMLParser, validationErrorOccurred validationError: Error) {}
    }
}
