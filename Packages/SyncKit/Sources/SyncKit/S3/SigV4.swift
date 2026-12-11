import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// AWS Signature Version 4 (`Authorization` header), written over HMAC-SHA256 of CryptoKit / swift-crypto.
/// Tested with the vectors of the AWS documentation (`SigV4Tests`).
enum SigV4 {
    static let algorithm = "AWS4-HMAC-SHA256"

    /// Date, region and service of one signature.
    struct Scope: Sendable {
        var date: Date
        var region: String
        var service: String

        private func format(_ pattern: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = pattern
            return formatter.string(from: date)
        }

        /// `20130524`
        var stamp: String { format("yyyyMMdd") }
        /// `20130524T000000Z`, the value of `x-amz-date`.
        var amzDate: String { format("yyyyMMdd'T'HHmmss'Z'") }
        var text: String { "\(stamp)/\(region)/\(service)/aws4_request" }
    }

    /// What is signed of a request. `path` is the path as it is sent (already percent-encoded once, as S3 wants
    /// it); `headers` are all headers that are signed (names in any case).
    struct Request {
        var method: String
        var path: String
        var query: [(name: String, value: String)]
        var headers: [String: String]
        var payloadHash: String
    }

    /// The canonical request and the list of signed header names.
    static func canonicalRequest(_ request: Request) -> (text: String, signedHeaders: String) {
        let sorted = request.headers.map { (name: $0.key.lowercased(), value: normalize($0.value)) }
            .sorted { $0.name < $1.name }
        let canonicalHeaders = sorted.map { "\($0.name):\($0.value)\n" }.joined()
        let signedHeaders = sorted.map(\.name).joined(separator: ";")
        let text = [
            request.method, request.path.isEmpty ? "/" : request.path, S3Encoding.query(request.query),
            canonicalHeaders, signedHeaders, request.payloadHash,
        ].joined(separator: "\n")
        return (text, signedHeaders)
    }

    /// Leading and trailing blanks removed, runs of blanks collapsed to one space.
    private static func normalize(_ value: String) -> String {
        value.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    static func signature(secret: String, scope: Scope, canonicalRequest: String) -> String {
        let stringToSign = [
            algorithm, scope.amzDate, scope.text, ContentHash.sha256Hex(Data(canonicalRequest.utf8)),
        ].joined(separator: "\n")
        var key = hmac(Data(("AWS4" + secret).utf8), Data(scope.stamp.utf8))
        for part in [scope.region, scope.service, "aws4_request"] { key = hmac(key, Data(part.utf8)) }
        return hmac(key, Data(stringToSign.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Value of the `Authorization` header.
    static func authorization(accessKey: String, secret: String, scope: Scope, request: Request) -> String {
        let canonical = canonicalRequest(request)
        let signature = signature(secret: secret, scope: scope, canonicalRequest: canonical.text)
        return "\(algorithm) Credential=\(accessKey)/\(scope.text), SignedHeaders=\(canonical.signedHeaders), "
            + "Signature=\(signature)"
    }

    private static func hmac(_ key: Data, _ message: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }
}
