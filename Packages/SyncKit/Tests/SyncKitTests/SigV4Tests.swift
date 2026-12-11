import Foundation
import Testing

@testable import SyncKit

/// The examples of "Signature Calculations for the Authorization Header" in the Amazon S3 documentation and the
/// `get-vanilla` case of the AWS Signature V4 test suite. The keys are the example keys of that documentation.
@Suite struct SigV4Tests {
    private static let accessKey = "AKIAIOSFODNN7EXAMPLE"
    private static let secret = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
    private static let emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    private func scope(_ seconds: TimeInterval, region: String = "us-east-1", service: String = "s3") -> SigV4.Scope {
        SigV4.Scope(date: Date(timeIntervalSince1970: seconds), region: region, service: service)
    }

    /// 2013-05-24T00:00:00Z
    private var documentationDate: SigV4.Scope { scope(1_369_353_600) }

    private func authorization(_ request: SigV4.Request) -> String {
        SigV4.authorization(accessKey: Self.accessKey, secret: Self.secret, scope: documentationDate, request: request)
    }

    @Test func scopeFormatsTheDate() {
        #expect(documentationDate.stamp == "20130524")
        #expect(documentationDate.amzDate == "20130524T000000Z")
        #expect(documentationDate.text == "20130524/us-east-1/s3/aws4_request")
    }

    @Test func getObjectWithRange() {
        let headers = [
            "Host": "examplebucket.s3.amazonaws.com", "Range": "bytes=0-9", "x-amz-content-sha256": Self.emptyHash,
            "x-amz-date": "20130524T000000Z",
        ]
        let canonical = SigV4.canonicalRequest(
            SigV4.Request(method: "GET", path: "/test.txt", query: [], headers: headers, payloadHash: Self.emptyHash))
        #expect(canonical.signedHeaders == "host;range;x-amz-content-sha256;x-amz-date")
        #expect(
            ContentHash.sha256Hex(Data(canonical.text.utf8))
                == "7344ae5b7ee6c3e7e6b0fe0640412a37625d1fbfff95c48bbb2dc43964946972")
        let authorization = authorization(
            SigV4.Request(method: "GET", path: "/test.txt", query: [], headers: headers, payloadHash: Self.emptyHash))
        #expect(
            authorization
                == "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, "
                + "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, "
                + "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    }

    @Test func putObjectWithSpecialCharactersInTheKey() {
        let body = Data("Welcome to Amazon S3.".utf8)
        let hash = ContentHash.sha256Hex(body)
        #expect(hash == "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072")
        let headers = [
            "Host": "examplebucket.s3.amazonaws.com", "Date": "Fri, 24 May 2013 00:00:00 GMT",
            "x-amz-date": "20130524T000000Z", "x-amz-storage-class": "REDUCED_REDUNDANCY",
            "x-amz-content-sha256": hash,
        ]
        // `$` in the key is sent as %24.
        let path = "/" + S3Encoding.encode("test$file.text")
        #expect(path == "/test%24file.text")
        let authorization = authorization(
            SigV4.Request(method: "PUT", path: path, query: [], headers: headers, payloadHash: hash))
        #expect(authorization.hasSuffix("Signature=98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd"))
        #expect(authorization.contains("SignedHeaders=date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class"))
    }

    @Test func getBucketLifecycle() {
        let headers = [
            "Host": "examplebucket.s3.amazonaws.com", "x-amz-content-sha256": Self.emptyHash,
            "x-amz-date": "20130524T000000Z",
        ]
        let authorization = authorization(
            SigV4.Request(
                method: "GET", path: "/", query: [(name: "lifecycle", value: "")], headers: headers,
                payloadHash: Self.emptyHash))
        #expect(authorization.hasSuffix("Signature=fea454ca298b7da1c68078a5d1bdbfbbe0d65c699e0f91ac7a200a0136783543"))
    }

    @Test func listObjectsWithSortedQuery() {
        let headers = [
            "Host": "examplebucket.s3.amazonaws.com", "x-amz-content-sha256": Self.emptyHash,
            "x-amz-date": "20130524T000000Z",
        ]
        // The parameters are given in the wrong order: they are sorted by name.
        let authorization = authorization(
            SigV4.Request(
                method: "GET", path: "/", query: [(name: "prefix", value: "J"), (name: "max-keys", value: "2")],
                headers: headers, payloadHash: Self.emptyHash))
        #expect(authorization.hasSuffix("Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7"))
    }

    @Test func getVanillaOfTheTestSuite() {
        let headers = ["Host": "example.amazonaws.com", "X-Amz-Date": "20150830T123600Z"]
        // 2015-08-30T12:36:00Z
        let authorization = SigV4.authorization(
            accessKey: "AKIDEXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
            scope: scope(1_440_938_160, service: "service"),
            request: SigV4.Request(
                method: "GET", path: "/", query: [], headers: headers, payloadHash: Self.emptyHash))
        #expect(
            authorization
                == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, "
                + "SignedHeaders=host;x-amz-date, "
                + "Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
    }

    @Test func headerValuesAreTrimmedAndCollapsed() {
        let canonical = SigV4.canonicalRequest(
            SigV4.Request(
                method: "GET", path: "/", query: [], headers: ["Host": "h", "My-Header": "  a   b \t c  "],
                payloadHash: Self.emptyHash))
        #expect(canonical.text.contains("\nmy-header:a b c\n"))
    }

    @Test func uriEncoding() {
        #expect(S3Encoding.encode("a b+c&d=e/f~g-h_i.j") == "a%20b%2Bc%26d%3De%2Ff~g-h_i.j")
        #expect(S3Encoding.encode("a b/č", keepSlash: true) == "a%20b/%C4%8D")
        #expect(
            S3Encoding.query([(name: "b", value: "2 3"), (name: "a", value: "x/y"), (name: "a", value: "1")])
                == "a=1&a=x%2Fy&b=2%203")
        #expect(S3Encoding.decodeListValue("a+b%2Bc%20d/%C4%8D") == "a b+c d/č")
    }
}
