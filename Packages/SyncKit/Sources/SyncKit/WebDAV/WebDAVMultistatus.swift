import Foundation

#if canImport(FoundationXML)
import FoundationXML
#endif

/// One `response` of a `207 Multi-Status` answer to `PROPFIND`.
struct DAVResource: Equatable {
    /// The `href` as sent by the server (percent-encoded, a path or an absolute URL).
    var href: String
    var isCollection = false
    var etag: String?
    var contentLength: Int64?
    var lastModified: String?
    /// Time of the server's answer (`Date` header), the "now" of the server for ``lastModified``.
    var observed: Date?
    /// A failure status of the whole `response` (or of every property block): `403` for a folder the account may
    /// not read. Such a resource says nothing about its content, so it must not be listed as an empty file.
    var failureStatus: Int?
}

/// Parser of `PROPFIND` answers. Only properties of a `propstat` with status 2xx are taken (a `404` block with an
/// empty `getetag` must not overwrite a real value, ADR 0003).
enum WebDAVMultistatus {
    static func parse(_ data: Data) throws -> [DAVResource] {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        let delegate = Delegate()
        parser.delegate = delegate
        guard parser.parse(), delegate.error == nil else {
            throw SyncAdapterError.server("malformed PROPFIND answer")
        }
        return delegate.resources
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var resources: [DAVResource] = []
        var error: Error?

        private var current: DAVResource?
        private var propertiesOfBlock = DAVResource(href: "")
        private var blockIsCollection = false
        private var text = ""
        private var stack: [String] = []
        private var statusText = ""
        private var hasSuccessfulBlock = false
        private var blockFailure: Int?
        private var responseStatus: Int?

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String]
        ) {
            stack.append(elementName)
            text = ""
            switch elementName {
            case "response":
                current = DAVResource(href: "")
                hasSuccessfulBlock = false
                blockFailure = nil
                responseStatus = nil
            case "propstat":
                propertiesOfBlock = DAVResource(href: "")
                blockIsCollection = false
                statusText = ""
            case "collection" where stack.contains("resourcetype"): blockIsCollection = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?
        ) {
            defer { _ = stack.popLast() }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "href" where stack.dropLast().last == "response": current?.href = value
            case "getetag": propertiesOfBlock.etag = value.isEmpty ? nil : value
            case "getcontentlength": propertiesOfBlock.contentLength = Int64(value)
            case "getlastmodified": propertiesOfBlock.lastModified = value.isEmpty ? nil : value
            case "status" where stack.dropLast().last == "propstat": statusText = value
            case "status" where stack.dropLast().last == "response": responseStatus = Self.code(value)
            case "propstat":
                guard Self.isSuccess(statusText), var resource = current else {
                    // 404 only says that a property does not exist; anything else is a refusal.
                    if let code = Self.code(statusText), code != 404, !(200..<300).contains(code) {
                        blockFailure = blockFailure ?? code
                    }
                    break
                }
                hasSuccessfulBlock = true
                resource.isCollection = resource.isCollection || blockIsCollection
                resource.etag = propertiesOfBlock.etag ?? resource.etag
                resource.contentLength = propertiesOfBlock.contentLength ?? resource.contentLength
                resource.lastModified = propertiesOfBlock.lastModified ?? resource.lastModified
                current = resource
            case "response":
                if var finished = current {
                    if let code = responseStatus, !(200..<300).contains(code) {
                        finished.failureStatus = code
                    } else if !hasSuccessfulBlock, let code = blockFailure {
                        finished.failureStatus = code
                    }
                    resources.append(finished)
                }
                current = nil
            default: break
            }
            text = ""
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { error = parseError }

        private static func code(_ status: String) -> Int? {
            let parts = status.split(separator: " ")
            return parts.count >= 2 ? Int(parts[1]) : nil
        }

        /// `HTTP/1.1 200 OK`; a block without a status is taken as successful (lenient servers).
        private static func isSuccess(_ status: String) -> Bool {
            let parts = status.split(separator: " ")
            guard parts.count >= 2, let code = Int(parts[1]) else { return status.isEmpty }
            return (200..<300).contains(code)
        }
    }
}
