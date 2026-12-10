import Foundation

struct Resp: Sendable {
    var status: Int
    var headers: [String: String]  // názvy malými písmeny
    var body: Data
    var text: String { String(decoding: body, as: UTF8.self) }
}

struct Entry: Sendable {
    var href: String          // dekódovaná cesta
    var etag: String?
    var lastModified: String?
    var isCollection = false
    var length: Int?
    /// Poslední složka cesty jako unicode skaláry (bez normalizace).
    var name: String {
        let trimmed = href.hasSuffix("/") ? String(href.dropLast()) : href
        return String(trimmed.split(separator: "/", omittingEmptySubsequences: true).last ?? "")
    }
}

/// Zabrání automatickému následování přesměrování, aby šlo vidět skutečný stav.
final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

struct Client: Sendable {
    let base: String          // končí „/“
    let authHeader: String?
    let session: URLSession

    init(base: String, user: String?, pass: String?) {
        self.base = base.hasSuffix("/") ? base : base + "/"
        if let user, let pass {
            authHeader = "Basic " + Data("\(user):\(pass)".utf8).base64EncodedString()
        } else {
            authHeader = nil
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 600
        cfg.timeoutIntervalForResource = 1200
        cfg.httpShouldSetCookies = false
        session = URLSession(configuration: cfg)
    }

    /// Cesta po složkách se kóduje zvlášť, unicode skaláry zůstávají tak, jak jsou.
    static func encode(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/+?#%&;:@=,$!*'()[]")
        return path.split(separator: "/", omittingEmptySubsequences: false).map {
            String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0)
        }.joined(separator: "/")
    }

    func url(_ path: String) -> URL {
        URL(string: base + Client.encode(path))!
    }

    /// `exact: false`: u MKCOL se doplní koncové „/“ (nginx jinak vrací 409).
    func request(_ method: String, _ path: String, headers: [String: String] = [:],
                 body: Data? = nil, file: URL? = nil, exact: Bool = false) async throws -> Resp {
        let path = (method == "MKCOL" && !exact && !path.hasSuffix("/")) ? path + "/" : path
        var req = URLRequest(url: url(path))
        req.httpMethod = method
        if let authHeader { req.setValue(authHeader, forHTTPHeaderField: "Authorization") }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let data: Data
        let response: URLResponse
        let delegate = NoRedirect()
        if let file {
            (data, response) = try await session.upload(for: req, fromFile: file, delegate: delegate)
        } else {
            req.httpBody = body
            (data, response) = try await session.data(for: req, delegate: delegate)
        }
        let http = response as! HTTPURLResponse
        var h: [String: String] = [:]
        for (k, v) in http.allHeaderFields { h["\(k)".lowercased()] = "\(v)" }
        return Resp(status: http.statusCode, headers: h, body: data)
    }

    func put(_ path: String, _ text: String, headers: [String: String] = [:]) async throws -> Resp {
        try await request("PUT", path, headers: headers, body: Data(text.utf8))
    }

    func get(_ path: String) async throws -> Resp { try await request("GET", path) }

    func propfind(_ path: String, depth: String?) async throws -> (Resp, [Entry]) {
        var h = ["Content-Type": "application/xml"]
        if let depth { h["Depth"] = depth }
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:getetag/><d:getlastmodified/><d:resourcetype/><d:getcontentlength/></d:prop></d:propfind>
        """
        let r = try await request("PROPFIND", path, headers: h, body: Data(body.utf8))
        return (r, r.status == 207 ? parseMultistatus(r.body) : [])
    }

    /// Výsledek dotazu na ETag: chyba PROPFIND se liší od úspěšné odpovědi bez ETagu.
    enum Tag: Equatable, Sendable {
        case error(Int)
        case absent
        case value(String)
        var text: String? { if case .value(let v) = self { return v } else { return nil } }
    }

    func tag(_ path: String) async throws -> Tag {
        let (r, e) = try await propfind(path, depth: "0")
        guard r.status == 207 else { return .error(r.status) }
        if let t = e.first?.etag { return .value(t) }
        return .absent
    }

    /// ETag jedné položky přes PROPFIND Depth 0 (nil = server ETag nevrací). Při ne-207 vyhodí chybu.
    func etag(_ path: String) async throws -> String? {
        switch try await tag(path) {
        case .error(let st): throw NSError(domain: "PROPFIND", code: st, userInfo: [NSLocalizedDescriptionKey: "PROPFIND \(path) vrátil \(st)"])
        case .absent: return nil
        case .value(let v): return v
        }
    }
}

// MARK: - Parsování multistatus

func parseMultistatus(_ data: Data) -> [Entry] {
    final class P: NSObject, XMLParserDelegate {
        var entries: [Entry] = []
        var cur: Entry?
        var text = ""
        var inResourceType = false
        var ps = Entry(href: "")   // vlastnosti aktuálního propstat; přijmou se jen při stavu 2xx
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            switch name {
            case "response": cur = Entry(href: "")
            case "propstat": ps = Entry(href: "")
            case "resourcetype": inResourceType = true
            case "collection": if inResourceType { ps.isCollection = true }
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                    qualifiedName: String?) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "href": if cur != nil && cur!.href.isEmpty { cur!.href = t.removingPercentEncoding ?? t }
            case "getetag": ps.etag = t.isEmpty ? nil : t
            case "getlastmodified": ps.lastModified = t.isEmpty ? nil : t
            case "getcontentlength": ps.length = Int(t)
            case "status":
                // „HTTP/1.1 200 OK“: jen 2xx propstat se přenese do položky
                let parts = t.split(separator: " ")
                if cur != nil, parts.count >= 2, parts[1].hasPrefix("2") {
                    if ps.etag != nil { cur!.etag = ps.etag }
                    if ps.lastModified != nil { cur!.lastModified = ps.lastModified }
                    if ps.length != nil { cur!.length = ps.length }
                    if ps.isCollection { cur!.isCollection = true }
                }
            case "resourcetype": inResourceType = false
            case "response": if let c = cur { entries.append(c) }; cur = nil
            default: break
            }
        }
    }
    let p = P()
    let xml = XMLParser(data: data)
    xml.shouldProcessNamespaces = true
    xml.delegate = p
    xml.parse()
    return p.entries
}
