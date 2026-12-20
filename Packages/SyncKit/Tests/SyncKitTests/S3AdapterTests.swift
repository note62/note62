import Foundation
import Testing

@testable import SyncKit

@Suite struct S3AdapterTests {
    private func makeAdapter(
        _ server: FakeS3Server, configuration: S3Configuration = FakeS3Server.configuration()
    ) async throws -> S3Adapter {
        try await S3Endpoint.fake(server, configuration: configuration).adapter()
    }

    private func server(
        _ configuration: S3Configuration = FakeS3Server.configuration(), quirks: FakeS3Server.Quirks = .init()
    ) -> FakeS3Server {
        FakeS3Server(configuration: configuration, quirks: quirks)
    }

    // MARK: URLs

    @Test func pathStyleAndVirtualHostUrls() throws {
        let path = S3Configuration(
            endpoint: URL(string: "http://localhost:9000")!, region: "us-east-1", bucket: "notes", prefix: "/My Vault/")
        #expect(path.prefix == "My Vault")
        let object = try #require(path.target(key: "My Vault/Složka/a b+c.md", query: ""))
        #expect(object.url.absoluteString == "http://localhost:9000/notes/My%20Vault/Slo%C5%BEka/a%20b%2Bc.md")
        #expect(object.host == "localhost:9000")
        #expect(object.path == "/notes/My%20Vault/Slo%C5%BEka/a%20b%2Bc.md")
        #expect(
            try #require(path.target(key: nil, query: "list-type=2")).url.absoluteString
                == "http://localhost:9000/notes?list-type=2")

        let aws = S3Configuration.aws(region: "eu-central-1", bucket: "my-notes")
        let virtual = try #require(aws.target(key: "a.md", query: ""))
        #expect(virtual.url.absoluteString == "https://my-notes.s3.eu-central-1.amazonaws.com/a.md")
        #expect(virtual.host == "my-notes.s3.eu-central-1.amazonaws.com")
        let root = try #require(aws.target(key: nil, query: ""))
        #expect(root.path == "/")

        // The default port is not part of the `Host` header; an endpoint with a path (a proxy) keeps it.
        let proxied = S3Configuration(
            endpoint: URL(string: "https://example.test:443/s3/")!, region: "auto", bucket: "b")
        let proxiedTarget = try #require(proxied.target(key: "k", query: ""))
        #expect(proxiedTarget.url.absoluteString == "https://example.test/s3/b/k")
        #expect(proxiedTarget.host == "example.test")
    }

    @Test func identifierHasNoCredentialsAndIgnoresAddressingStyle() async throws {
        let first = try await makeAdapter(server())
        #expect(first.identifier == "s3:fake.test:9000/notes/vault")
        let virtual = FakeS3Server.configuration(addressing: .virtualHost)
        #expect(try await makeAdapter(server(virtual), configuration: virtual).identifier == first.identifier)
        #expect(!first.identifier.contains(FakeS3Server.secretKey))
    }

    // MARK: Parsing

    @Test func listingPageIsParsed() throws {
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
              <Name>notes</Name><Prefix>vault/</Prefix><KeyCount>2</KeyCount><MaxKeys>2</MaxKeys>
              <EncodingType>url</EncodingType><IsTruncated>true</IsTruncated>
              <NextContinuationToken>1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=</NextContinuationToken>
              <Contents><Key>vault/Pozn%C3%A1mka+a%2Bb.md</Key><LastModified>2026-12-11T10:00:00.000Z</LastModified>
                <ETag>&quot;d41d8cd98f00b204e9800998ecf8427e&quot;</ETag><Size>12</Size><StorageClass>STANDARD</StorageClass></Contents>
              <Contents><Key>vault/b.md</Key><ETag>&quot;abc-3&quot;</ETag><Size>0</Size></Contents>
            </ListBucketResult>
            """
        let page = try S3ListPage.parse(Data(xml.utf8))
        #expect(page.isTruncated)
        #expect(page.nextToken == "1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=")
        #expect(page.objects.map(\.key) == ["vault/Poznámka a+b.md", "vault/b.md"])
        #expect(page.objects.map(\.etag) == ["\"d41d8cd98f00b204e9800998ecf8427e\"", "\"abc-3\""])
        #expect(page.objects.map(\.size) == [12, 0])
    }

    @Test func emptyListingAndNonListingAnswers() throws {
        let empty =
            "<ListBucketResult><Name>b</Name><KeyCount>0</KeyCount><IsTruncated>false</IsTruncated></ListBucketResult>"
        let page = try S3ListPage.parse(Data(empty.utf8))
        #expect(page.objects.isEmpty && !page.isTruncated && page.nextToken == nil)
        #expect(throws: SyncAdapterError.self) { try S3ListPage.parse(Data("<html>proxy error</html>".utf8)) }
        #expect(throws: SyncAdapterError.self) { try S3ListPage.parse(Data("<ListBucketResult".utf8)) }
        let error = "<Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message></Error>"
        #expect(S3XML.errorCode(Data(error.utf8)) == "NoSuchKey")
        #expect(S3XML.errorCode(Data()) == nil)
    }

    // MARK: Contract

    @Test func contractWithFullFeatures() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        #expect(adapter.capabilities == [.conditionalWrite, .serverSideMove, .folders])
        try await runAdapterContract(adapter)
        #expect(fake.keys().allSatisfy { $0.hasPrefix("vault/") })
    }

    @Test func contractWithVirtualHostAndWithoutPrefix() async throws {
        let configuration = FakeS3Server.configuration(prefix: "", addressing: .virtualHost)
        try await runAdapterContract(try await makeAdapter(server(configuration), configuration: configuration))
    }

    @Test func contractWithoutAnyConditionSupport() async throws {
        let fake = server(
            quirks: .init(honorsPutConditions: false, honorsDeleteCondition: false, honorsCopyCondition: false))
        let adapter = try await makeAdapter(fake)
        #expect(!adapter.capabilities.contains(.conditionalWrite))
        #expect(adapter.profile.protection == .no)
        try await runAdapterContract(adapter)
    }

    @Test func contractWithoutConditionalDeleteAndCopy() async throws {
        let fake = server(quirks: .init(honorsDeleteCondition: false, honorsCopyCondition: false))
        let adapter = try await makeAdapter(fake)
        #expect(adapter.capabilities.contains(.conditionalWrite))
        #expect(!adapter.profile.conditionalDelete && !adapter.profile.conditionalCopy)
        try await runAdapterContract(adapter)
    }

    @Test func contractWithSmallPagesAndWithoutEncodingType() async throws {
        try await runAdapterContract(try await makeAdapter(server(quirks: .init(pageSize: 1))))
        try await runAdapterContract(try await makeAdapter(server(quirks: .init(ignoresEncodingType: true))))
    }

    // MARK: Listing

    @Test func listingFollowsPagesAndStaysInThePrefix() async throws {
        let fake = server(quirks: .init(pageSize: 2))
        let adapter = try await makeAdapter(fake)
        for index in 0..<7 { fake.put("vault/n\(index).md", Data("\(index)".utf8)) }
        fake.put("vault2/other.md", Data("x".utf8))  // a sibling folder with the same beginning
        fake.put("elsewhere.md", Data("x".utf8))
        let listing = try await adapter.list(since: nil)
        #expect(listing.entries.map(\.path) == (0..<7).map { "n\($0).md" })
        #expect(listing.isComplete)
        let listRequests = fake.recordedRequests().filter {
            $0.method == "GET" && $0.url.query?.contains("list-type=2") == true
        }
        // 4 pages for the files, the probe saw none.
        #expect(listRequests.count == 4)
        #expect(listRequests.allSatisfy { $0.url.query?.contains("prefix=vault%2F") == true })
        #expect(listRequests.dropFirst().allSatisfy { $0.url.query?.contains("continuation-token=page-") == true })
    }

    @Test func thePageSizeIsSentAsMaxKeys() async throws {
        let fake = server()
        let endpoint = try await S3Endpoint.fake(fake)
        for index in 0..<5 { fake.put("vault/n\(index).md", Data("x".utf8)) }
        let listing = try await endpoint.adapter(pageSize: 2).list(since: nil)
        #expect(listing.entries.count == 5)
        let pages = fake.recordedRequests().filter { $0.url.query?.contains("max-keys=2") == true }
        #expect(pages.count == 3)
    }

    @Test func listingSkipsMarkersExcludedFoldersAndNamesNotInNFC() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        fake.put("vault/Folder/", Data())  // a folder marker made by a console
        fake.put("vault/.git/config", Data("x".utf8))
        fake.put("vault/Notes/.trash/old.md", Data("x".utf8))
        fake.put("vault/.note62-probe-1234/a.txt", Data("x".utf8))
        fake.put("vault/ok.md", Data("ok".utf8))
        // The fake keeps keys as Swift strings, which cannot hold NFC and NFD spellings apart: a canned listing.
        let listed = fake.keys()
        var xml = "<ListBucketResult><IsTruncated>false</IsTruncated>"
        for key in listed + ["vault/Cafe\u{301}.md", "vault/Caf\u{E9}.md"] {
            xml += "<Contents><Key>\(key)</Key><ETag>&quot;e&quot;</ETag><Size>1</Size></Contents>"
        }
        fake.forcedListing = Data((xml + "</ListBucketResult>").utf8)
        let listing = try await adapter.list(since: nil)
        #expect(listing.entries.map(\.path) == ["Caf\u{E9}.md", "ok.md"])
        #expect(listing.entries.map(\.path).first?.unicodeScalars.count == 7)
        #expect(await adapter.listingIssues().count == 1)
        // The decomposed key collides with the composed one that is listed, whichever comes first.
        let problems = await adapter.listingProblems()
        #expect(problems == [ListingIssue(kind: .nameNotNFC, name: "Cafe\u{301}.md", collidesWith: "Caf\u{E9}.md")])
        let partner = try #require(problems.first?.collidesWith)
        #expect(partner.unicodeScalars.count == 7)
    }

    @Test func aKeyNotInNFCWithoutAComposedTwinNamesNoCollision() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        fake.forcedListing = Data(
            ("<ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>vault/Cafe\u{301}.md</Key>"
                + "<ETag>&quot;e&quot;</ETag><Size>1</Size></Contents></ListBucketResult>").utf8)
        let listing = try await adapter.list(since: nil)
        #expect(listing.entries.isEmpty)
        #expect(await adapter.listingProblems() == [ListingIssue(kind: .nameNotNFC, name: "Cafe\u{301}.md")])
    }

    @Test func removingANameNotInNFCDeletesTheKeyAsTheServerSpellsIt() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        try await adapter.removeUnaddressableName(ListingIssue(kind: .nameNotNFC, name: "Notes/Cafe\u{301}.md"))
        let delete = try #require(fake.recordedRequests().last { $0.method == "DELETE" })
        // The decomposed e (U+0065 U+0301), not the composed one (U+00E9).
        #expect(delete.url.absoluteString.hasSuffix("/vault/Notes/Cafe%CC%81.md"))
        await #expect(throws: SyncAdapterError.self) {
            try await adapter.removeUnaddressableName(ListingIssue(kind: .duplicateName, name: "a.md"))
        }
    }

    @Test func aTruncatedListingThatDoesNotContinueIsAnError() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        fake.forcedListing = Data(
            "<ListBucketResult><IsTruncated>true</IsTruncated></ListBucketResult>".utf8)
        await #expect(throws: SyncAdapterError.self) { try await adapter.list(since: nil) }
    }

    // MARK: Content hash and versions

    @Test func theHashIsWrittenAsMetadataAndReturned() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        let data = Data("hello".utf8)
        let hash = ContentHash.sha256Hex(data)
        let written = try await adapter.write("a.md", data: data, condition: .createOnly)
        #expect(written.contentHash == hash)
        #expect(fake.metadataHash("vault/a.md") == hash)
        #expect(try await adapter.stat("a.md")?.contentHash == hash)
        #expect(try await adapter.read("a.md").info.contentHash == hash)
        #expect(!adapter.capabilities.contains(.contentHash))  // listings carry no metadata
        // An object another client wrote has no metadata.
        fake.put("vault/b.md", Data("b".utf8))
        #expect(try await adapter.stat("b.md")?.contentHash == nil)
        #expect(try await adapter.read("b.md").info.contentHash == nil)
        // The version is the quoted ETag and never racy.
        #expect(try await adapter.list(since: nil).entries.allSatisfy { !$0.isRacy && $0.version.hasPrefix("\"") })
    }

    // MARK: Errors

    @Test func conditionsAnswerPreconditionFailed() async throws {
        let adapter = try await makeAdapter(server())
        let first = try await adapter.write("a.md", data: Data("1".utf8), condition: .createOnly)
        await #expect(throws: SyncAdapterError.preconditionFailed("a.md")) {
            try await adapter.write("a.md", data: Data("2".utf8), condition: .createOnly)
        }
        _ = try await adapter.write("a.md", data: Data("3".utf8), condition: .matches(version: first.version))
        await #expect(throws: SyncAdapterError.preconditionFailed("a.md")) {  // the version is old now
            try await adapter.write("a.md", data: Data("4".utf8), condition: .matches(version: first.version))
        }
        // `If-Match` on an object that is gone: S3 answers 404, the adapter says the remote side changed.
        try await adapter.delete("a.md", ifVersion: nil)
        await #expect(throws: SyncAdapterError.preconditionFailed("a.md")) {
            try await adapter.write("a.md", data: Data("5".utf8), condition: .matches(version: first.version))
        }
    }

    @Test func missingObjectsAndBuckets() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        await #expect(throws: SyncAdapterError.notFound("missing.md")) { try await adapter.read("missing.md") }
        #expect(try await adapter.stat("missing.md") == nil)
        await #expect(throws: SyncAdapterError.notFound("missing.md")) {
            try await adapter.move(from: "missing.md", to: "other.md")
        }
        // The same service, another bucket: NoSuchBucket.
        let other = S3Adapter(
            configuration: S3Configuration(
                endpoint: FakeS3Server.configuration().endpoint, region: "us-east-1", bucket: "elsewhere"),
            credentials: StaticS3CredentialProvider(FakeS3Server.credential), profile: adapter.profile, transport: fake)
        await #expect(throws: SyncAdapterError.notFound("bucket")) { try await other.list(since: nil) }
    }

    @Test func authenticationFailuresStopTheRun() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        let configuration = FakeS3Server.configuration()
        func with(_ credential: S3Credential?) -> S3Adapter {
            S3Adapter(
                configuration: configuration, credentials: StaticS3CredentialProvider(credential),
                profile: adapter.profile, transport: fake)
        }
        let wrongSecret = S3Credential(accessKeyID: FakeS3Server.accessKey, secretAccessKey: "not-the-secret")
        await #expect(throws: SyncAdapterError.unauthorized) { try await with(wrongSecret).list(since: nil) }
        await #expect(throws: SyncAdapterError.unauthorized) { try await with(nil).list(since: nil) }
        #expect(SyncAdapterError.unauthorized.abortsRun)
        fake.forcedStatus = (403, "AccessDenied")
        await #expect(throws: SyncAdapterError.unauthorized) { try await with(FakeS3Server.credential).stat("a.md") }
    }

    @Test func serverErrorsNameTheCodeButNeverTheSecret() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        fake.forcedStatus = (503, "SlowDown")
        do {
            _ = try await adapter.write("a.md", data: Data("x".utf8), condition: .createOnly)
            Issue.record("expected an error")
        } catch let error as SyncAdapterError {
            #expect(error == .server("PutObject: HTTP 503 SlowDown"))
            #expect(!"\(error)".contains(FakeS3Server.secretKey))  // the answer repeats the secret in its message
        }
        fake.forcedStatus = (500, "InternalError")
        await #expect(throws: SyncAdapterError.server("GetObject: HTTP 500 InternalError")) {
            try await adapter.read("a.md")
        }
        fake.forcedStatus = (413, "EntityTooLarge")
        await #expect(throws: SyncAdapterError.tooLarge("a.md")) {
            try await adapter.write("a.md", data: Data("x".utf8), condition: .createOnly)
        }
    }

    @Test func secretsStayOutOfRequestsAndDescriptions() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        _ = try await adapter.write("a.md", data: Data("x".utf8), condition: .createOnly)
        _ = try await adapter.list(since: nil)
        for request in fake.recordedRequests() {
            let text = request.url.absoluteString + request.headers.values.joined()
            #expect(!text.contains(FakeS3Server.secretKey))
            #expect(request.headers["Authorization"]?.contains("Credential=\(FakeS3Server.accessKey)/") == true)
        }
        let credential = S3Credential(accessKeyID: "id", secretAccessKey: "very-secret", sessionToken: "token-secret")
        for text in ["\(credential)", String(reflecting: credential)] {
            #expect(!text.contains("very-secret") && !text.contains("token-secret") && text.contains("id"))
        }
    }

    @Test func aSessionTokenIsSignedAndSent() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        let sts = S3Credential(
            accessKeyID: FakeS3Server.accessKey, secretAccessKey: FakeS3Server.secretKey, sessionToken: "temporary")
        let withToken = S3Adapter(
            configuration: FakeS3Server.configuration(), credentials: StaticS3CredentialProvider(sts),
            profile: adapter.profile, transport: fake)
        _ = try await withToken.list(since: nil)
        let last = try #require(fake.recordedRequests().last)
        #expect(last.headers["x-amz-security-token"] == "temporary")
        #expect(last.headers["Authorization"]?.contains("x-amz-security-token") == true)
    }

    @Test func networkFailuresAreNetworkErrors() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        fake.failBefore = { _ in true }
        await #expect(throws: SyncAdapterError.network("fake network failure")) { try await adapter.list(since: nil) }
    }

    // MARK: Move and delete

    @Test func moveNeverOverwrites() async throws {
        for quirks in [FakeS3Server.Quirks(), .init(honorsCopyCondition: false)] {
            let fake = server(quirks: quirks)
            let adapter = try await makeAdapter(fake)
            _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
            _ = try await adapter.write("b.md", data: Data("b".utf8), condition: .createOnly)
            await #expect(throws: SyncAdapterError.alreadyExists("b.md")) {
                try await adapter.move(from: "a.md", to: "b.md")
            }
            #expect(fake.data("vault/a.md") == Data("a".utf8) && fake.data("vault/b.md") == Data("b".utf8))
            let moved = try await adapter.move(from: "a.md", to: "Sub/c.md")
            #expect(moved.path == "Sub/c.md" && moved.contentHash == ContentHash.sha256Hex(Data("a".utf8)))
            #expect(fake.data("vault/a.md") == nil && fake.data("vault/Sub/c.md") == Data("a".utf8))
            #expect(fake.metadataHash("vault/Sub/c.md") == ContentHash.sha256Hex(Data("a".utf8)))
        }
    }

    @Test func anErrorInTheBodyOfACopyKeepsTheSource() async throws {
        let fake = server()
        let adapter = try await makeAdapter(fake)
        _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
        fake.quirks.copyFailsInBody = true
        await #expect(throws: SyncAdapterError.server("CopyObject: InternalError")) {
            try await adapter.move(from: "a.md", to: "b.md")
        }
        #expect(fake.data("vault/a.md") == Data("a".utf8) && fake.data("vault/b.md") == nil)
    }

    @Test func deleteIsConditionalWhereTheServiceCanAndChecksFirstWhereItCannot() async throws {
        for quirks in [FakeS3Server.Quirks(), .init(honorsDeleteCondition: false)] {
            let fake = server(quirks: quirks)
            let adapter = try await makeAdapter(fake)
            let written = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
            await #expect(throws: SyncAdapterError.preconditionFailed("a.md")) {
                try await adapter.delete("a.md", ifVersion: "\"0000\"")
            }
            #expect(fake.data("vault/a.md") != nil)
            let deletes = fake.recordedRequests().filter { $0.method == "DELETE" && $0.url.path.hasSuffix("a.md") }
            #expect(deletes.contains { $0.headers["If-Match"] != nil } == quirks.honorsDeleteCondition)
            try await adapter.delete("a.md", ifVersion: written.version)
            #expect(fake.data("vault/a.md") == nil)
            try await adapter.delete("a.md", ifVersion: written.version)  // gone already: not an error
        }
    }

    // MARK: Probe

    @Test func probeMeasuresTheService() async throws {
        let full = try await S3Endpoint.fake(server()).profile
        #expect(full.usableETags && full.conditionalMatch && full.conditionalCreate)
        #expect(full.conditionalDelete && full.conditionalCopy)
        #expect(full.protection == .yes && !full.isLimited && full.server == "FakeS3")

        let aws2024 = try await S3Endpoint.fake(
            server(quirks: .init(honorsDeleteCondition: false, honorsCopyCondition: false))
        ).profile
        #expect(aws2024.protection == .yes && !aws2024.conditionalDelete && !aws2024.conditionalCopy)

        let none = try await S3Endpoint.fake(server(quirks: .init(honorsPutConditions: false))).profile
        #expect(none.usableETags && none.isLimited && none.protection == .no)
        #expect(none.capabilities == [.serverSideMove, .folders])
    }

    @Test func probeLeavesNothingBehindAndReportsAccountProblems() async throws {
        let fake = server()
        _ = try await S3Endpoint.fake(fake)
        #expect(fake.keys().isEmpty)
        let configuration = FakeS3Server.configuration()
        await #expect(throws: SyncAdapterError.unauthorized) {
            try await S3Adapter.probe(
                configuration: configuration, credentials: StaticS3CredentialProvider(nil), transport: fake)
        }
        let missing = S3Configuration(endpoint: configuration.endpoint, region: "us-east-1", bucket: "elsewhere")
        await #expect(throws: SyncAdapterError.notFound("bucket")) {
            try await S3Adapter.probe(
                configuration: missing, credentials: StaticS3CredentialProvider(FakeS3Server.credential),
                transport: fake)
        }
    }

    @Test func profileSurvivesJSON() throws {
        var profile = S3ServerProfile()
        profile.usableETags = true
        profile.conditionalCopy = true
        let decoded = try JSONDecoder().decode(S3ServerProfile.self, from: try JSONEncoder().encode(profile))
        #expect(decoded == profile)
    }

    // MARK: Engine

    @Test func twoDevicesSynchronizeThroughS3() async throws {
        let fake = server()
        let endpoint = try await S3Endpoint.fake(fake)
        let clock = TestClock()
        let mac = TestDevice("Mac", clock: clock, adapter: endpoint.adapter(), hooks: AdapterHooks())
        let phone = TestDevice("Phone", clock: clock, adapter: endpoint.adapter(), hooks: AdapterHooks())
        await mac.edit("Notes/a.md", "1\n2\n3\n4\n5\n")
        await mac.edit("pic.bin", "binary")
        try await mac.sync()
        try await phone.sync()
        #expect(await phone.local.text("Notes/a.md") == "1\n2\n3\n4\n5\n")

        await mac.edit("Notes/a.md", "ONE\n2\n3\n4\n5\n")
        await phone.edit("Notes/a.md", "1\n2\n3\n4\nFIVE\n")
        try await mac.sync()
        let merged = try await phone.sync()
        #expect(merged.merged == ["Notes/a.md"])
        try await mac.sync()
        #expect(await mac.local.text("Notes/a.md") == "ONE\n2\n3\n4\nFIVE\n")

        let content = try #require(await mac.local.text("pic.bin"))
        await mac.local.remove("pic.bin")
        await mac.edit("Files/pic.bin", content)
        let moved = try await mac.sync()
        #expect(moved.moved == [.init(from: "pic.bin", to: "Files/pic.bin", wasUploaded: true)])
        try await phone.sync()
        #expect(await phone.local.text("Files/pic.bin") == "binary")
        // The folders of the files have their markers (#982).
        #expect(fake.keys() == ["vault/Files/", "vault/Files/pic.bin", "vault/Notes/", "vault/Notes/a.md"])
    }
}
