import Foundation

/// The rules of Word that the schema does not say, checked on the XML the writer wrote: a cell ends with a
/// paragraph, a table has a row, two tables never touch (they would merge). Every test of the Word export runs it.
final class DocxInvariants: NSObject, XMLParserDelegate {
    private(set) var violations: [String] = []
    /// The names of the children of every element that is open.
    private var stack: [(name: String, children: [String])] = []

    static func violations(in xml: String) -> [String] {
        let checker = DocxInvariants()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = checker
        if !parser.parse() { return ["not well-formed: \(parser.parserError?.localizedDescription ?? "")"] }
        return checker.violations
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        if name == "w:tbl", stack.last?.children.last == "w:tbl" { violations.append("two tables are adjacent") }
        if !stack.isEmpty { stack[stack.count - 1].children.append(name) }
        stack.append((name, []))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard let closed = stack.popLast() else { return }
        if name == "w:tbl", !closed.children.contains("w:tr") { violations.append("a table has no row") }
        if name == "w:tc" {
            let content = closed.children.filter { $0 != "w:tcPr" }
            if content.last != "w:p" { violations.append("a cell ends with \(content.last ?? "nothing")") }
        }
    }
}
