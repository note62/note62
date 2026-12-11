import Foundation

#if canImport(FoundationXML)
import FoundationXML
#endif

/// One text element of an XML document and where it is (`ListBucketResult/Contents/Key`).
struct S3XMLLeaf: Equatable {
    var path: String
    var text: String
}

/// Reads the XML answers of S3 into a flat list of text elements, in document order (the answers are small and
/// regular, a stream of leaves is all `ListObjectsV2`, errors and `CopyObject` results need).
enum S3XML {
    static func leaves(_ data: Data) throws -> [S3XMLLeaf] {
        let collector = Collector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { throw SyncAdapterError.server("malformed XML answer") }
        return collector.leaves
    }

    /// The `Code` of an error answer (`NoSuchKey`, `SignatureDoesNotMatch`, ...). The `Message` is never used:
    /// S3 puts parts of the request into it.
    static func errorCode(_ data: Data) -> String? {
        guard !data.isEmpty, let leaves = try? leaves(data) else { return nil }
        return leaves.first { $0.path == "Error/Code" }?.text
    }

    private final class Collector: NSObject, XMLParserDelegate {
        var leaves: [S3XMLLeaf] = []
        private var stack: [String] = []
        private var texts: [String] = []
        private var hasChild: [Bool] = []

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
        ) {
            if !hasChild.isEmpty { hasChild[hasChild.count - 1] = true }
            stack.append(elementName)
            texts.append("")
            hasChild.append(false)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if !texts.isEmpty { texts[texts.count - 1] += string }
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
        ) {
            if hasChild.removeLast() == false {
                leaves.append(S3XMLLeaf(path: stack.joined(separator: "/"), text: texts.last ?? ""))
            }
            stack.removeLast()
            texts.removeLast()
        }
    }
}

/// One page of `ListObjectsV2`.
struct S3ListPage: Equatable {
    struct Object: Equatable {
        var key: String
        var etag: String
        var size: Int64
    }

    var objects: [Object] = []
    var isTruncated = false
    var nextToken: String?

    static func parse(_ data: Data) throws -> S3ListPage {
        let leaves = try S3XML.leaves(data)
        guard leaves.contains(where: { $0.path.hasPrefix("ListBucketResult") }) else {
            throw SyncAdapterError.server("unexpected answer to a listing")
        }
        // With `encoding-type=url` keys come percent-encoded (and with `+` for a space).
        let urlEncoded = leaves.contains { $0.path == "ListBucketResult/EncodingType" && $0.text == "url" }
        var page = S3ListPage()
        var current: Object?
        func finish() {
            if let current { page.objects.append(current) }
            current = nil
        }
        for leaf in leaves {
            switch leaf.path {
            case "ListBucketResult/Contents/Key":
                finish()
                current = Object(key: urlEncoded ? S3Encoding.decodeListValue(leaf.text) : leaf.text, etag: "", size: 0)
            case "ListBucketResult/Contents/ETag": current?.etag = leaf.text
            case "ListBucketResult/Contents/Size": current?.size = Int64(leaf.text) ?? 0
            case "ListBucketResult/IsTruncated": page.isTruncated = leaf.text == "true"
            case "ListBucketResult/NextContinuationToken": page.nextToken = leaf.text
            default: break
            }
        }
        finish()
        return page
    }
}
