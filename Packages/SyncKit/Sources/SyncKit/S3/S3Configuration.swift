import Foundation

/// Where the vault lives on an S3 compatible service (AWS S3, Garage, Cloudflare R2, Backblaze B2, ...).
public struct S3Configuration: Sendable, Equatable, Codable {
    /// How the bucket is put into the URL.
    public enum Addressing: String, Sendable, Codable {
        /// `https://endpoint/bucket/key`: Garage, Ceph, most self-hosted services.
        case pathStyle
        /// `https://bucket.endpoint/key`: AWS S3 (bucket names with dots do not match its TLS certificate).
        case virtualHost
    }

    /// Service endpoint without the bucket: `https://s3.eu-central-1.amazonaws.com`, `http://localhost:9000`,
    /// `https://<account>.r2.cloudflarestorage.com`.
    public var endpoint: URL
    /// Region used in the signature (`garage` for Garage, `auto` for Cloudflare R2).
    public var region: String
    public var bucket: String
    /// The vault folder inside the bucket, without leading and trailing slash; empty for the whole bucket.
    public var prefix: String
    public var addressing: Addressing

    public init(
        endpoint: URL, region: String, bucket: String, prefix: String = "", addressing: Addressing = .pathStyle
    ) {
        self.endpoint = endpoint
        self.region = region
        self.bucket = bucket
        self.prefix = prefix.precomposedStringWithCanonicalMapping.trimmingCharacters(
            in: CharacterSet(charactersIn: "/"))
        self.addressing = addressing
    }

    /// AWS S3 in a region, with virtual-host addressing.
    public static func aws(region: String, bucket: String, prefix: String = "") -> S3Configuration {
        S3Configuration(
            endpoint: URL(string: "https://s3.\(region).amazonaws.com")!, region: region, bucket: bucket,
            prefix: prefix, addressing: .virtualHost)
    }

    /// Where a request goes: the URL, the `Host` header value and the path as it is sent (percent-encoded).
    struct Target {
        var url: URL
        var host: String
        var path: String
    }

    /// `key` is the full object key (with the prefix), `nil` for the bucket itself. `query` is already encoded.
    func target(key: String?, query: String, normalizingKey: Bool = true) -> Target? {
        guard let scheme = endpoint.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let endpointHost = endpoint.host
        else { return nil }
        var host = endpointHost
        if addressing == .virtualHost { host = bucket + "." + host }
        if let port = endpoint.port, port != (scheme == "https" ? 443 : 80) { host += ":\(port)" }
        var path = ""
        for part in endpoint.path.split(separator: "/") { path += "/" + S3Encoding.encode(String(part)) }
        if addressing == .pathStyle { path += "/" + S3Encoding.encode(bucket) }
        if let key {
            path +=
                "/"
                + S3Encoding.encode(normalizingKey ? key.precomposedStringWithCanonicalMapping : key, keepSlash: true)
        } else if addressing == .virtualHost {
            path += "/"  // the bucket itself: `/` on its own host, `/bucket` (no slash) in the path
        }
        var text = "\(scheme)://\(host)\(path)"
        if !query.isEmpty { text += "?" + query }
        guard let url = URL(string: text) else { return nil }
        return Target(url: url, host: host, path: path)
    }

    /// Identifies the remote store; no credentials in it. A change resets the sync state.
    var identifier: String {
        let base = endpoint.path.split(separator: "/").map { "/" + String($0) }.joined()
        let port = endpoint.port.map { ":\($0)" } ?? ""
        var text = "s3:\(endpoint.host ?? "")\(port)\(base)/\(bucket)"
        if !prefix.isEmpty { text += "/" + prefix }
        return text
    }
}

enum S3Encoding {
    private static let unreserved = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".unicodeScalars)

    /// The URI encoding of AWS Signature V4: everything but `A-Z a-z 0-9 - . _ ~` becomes `%XX` of the UTF-8
    /// bytes (uppercase hex); `/` is kept when `keepSlash` (paths) and encoded otherwise (query values).
    static func encode(_ text: String, keepSlash: Bool = false) -> String {
        var output = ""
        for scalar in text.unicodeScalars {
            if unreserved.contains(scalar) || (keepSlash && scalar == "/") {
                output.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 { output += String(format: "%%%02X", byte) }
            }
        }
        return output
    }

    /// Query string with names and values encoded and sorted, the form that is both sent and signed.
    static func query(_ items: [(name: String, value: String)]) -> String {
        var pairs: [(name: String, value: String)] = []
        for item in items { pairs.append((name: encode(item.name), value: encode(item.value))) }
        pairs.sort { left, right in
            left.name == right.name ? left.value < right.value : left.name < right.name
        }
        return pairs.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
    }

    /// Reverse of the `encoding-type=url` of `ListObjectsV2`: `+` is a space, the rest is percent-encoding.
    static func decodeListValue(_ text: String) -> String {
        let spaced = text.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }
}
