import Foundation
import Testing

@testable import SyncKit

@Suite struct WebDAVAdapterTests {
    static let baseURL = URL(string: "http://fake.test/dav/vault/")!
    static let noSleep: @Sendable (TimeInterval) async -> Void = { _ in }

    private func makeAdapter(
        _ server: FakeWebDAVServer, credentials: StaticCredentialProvider = StaticCredentialProvider(nil),
        clock: TestClock? = nil
    ) async throws -> WebDAVAdapter {
        let sleeper: @Sendable (TimeInterval) async -> Void =
            clock.map { clock in { @Sendable seconds in clock.advance(by: seconds) } } ?? Self.noSleep
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: server, sleep: sleeper)
        return WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: server, sleep: Self.noSleep)
    }

    // MARK: Parsing and encoding

    @Test func multistatusParsingIgnoresFailedPropstatAndReadsAbsoluteHrefs() throws {
        let xml = """
            <?xml version="1.0"?>
            <d:multistatus xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">
              <d:response><d:href>/dav/vault/</d:href>
                <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype><d:getetag>"dir1"</d:getetag></d:prop>
                  <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
              <d:response><d:href>http://host/dav/vault/Pozn%C3%A1mka%20a.md</d:href>
                <d:propstat><d:prop><d:getetag>W/"abc"</d:getetag><d:getcontentlength>12</d:getcontentlength>
                  <d:getlastmodified>Thu, 10 Dec 2026 15:23:15 GMT</d:getlastmodified><d:resourcetype/></d:prop>
                  <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
                <d:propstat><d:prop><d:getetag/></d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat>
              </d:response>
            </d:multistatus>
            """
        let resources = try WebDAVMultistatus.parse(Data(xml.utf8))
        #expect(resources.count == 2)
        #expect(resources[0].isCollection && resources[0].etag == "\"dir1\"")
        #expect(!resources[1].isCollection)
        #expect(resources[1].etag == "W/\"abc\"")  // not overwritten by the empty one of the 404 block
        #expect(resources[1].contentLength == 12)
        #expect(resources[1].lastModified == "Thu, 10 Dec 2026 15:23:15 GMT")
    }

    @Test func malformedAnswerIsAServerError() {
        #expect(throws: SyncAdapterError.self) { try WebDAVMultistatus.parse(Data("<not xml".utf8)) }
    }

    @Test func pathsAreEncodedByScalarsInNFC() {
        #expect(WebDAVSession.encode("a b/c+d#e%f&g?h.md") == "a%20b/c%2Bd%23e%25f%26g%3Fh.md")
        #expect(WebDAVSession.encode("e\u{301}") == "%C3%A9")  // NFD input is sent as NFC
        #expect(WebDAVSession.encode("Složka/kůň") == "Slo%C5%BEka/k%C5%AF%C5%88")
    }

    @Test func hrefsAreMappedBackToVaultPaths() {
        let session = WebDAVSession(
            baseURL: URL(string: "https://h/remote.php/dav/files/me/My%20Vault/")!,
            credentials: StaticCredentialProvider(nil),
            transport: FakeWebDAVServer())
        #expect(
            session.relativePath(ofHref: "/remote.php/dav/files/me/My%20Vault/Notes/a%20b.md")?.raw == "Notes/a b.md")
        #expect(session.relativePath(ofHref: "https://h/remote.php/dav/files/me/My%20Vault/Notes/")?.raw == "Notes")
        #expect(session.relativePath(ofHref: "/remote.php/dav/files/me/My%20Vault/")?.raw == "")
        #expect(session.relativePath(ofHref: "/remote.php/dav/files/other/x.md") == nil)
    }

    // MARK: Probe

    @Test func probeOfAServerLikeNextcloudOrRcloneFindsEverythingItNeeds() async throws {
        let server = FakeWebDAVServer(quirks: .init(folderETags: true))
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server, sleep: Self.noSleep)
        #expect(profile.usableETags && profile.conditionalMatch && profile.conditionalCreate)
        #expect(profile.folderETags)
        #expect(!profile.depthInfinity)
        #expect(profile.protection == .yes && !profile.isLimited)
        #expect(profile.capabilities.contains(.conditionalWrite))
        #expect(server.filePaths().isEmpty)  // the probe folder is gone
    }

    @Test func probeOfAServerThatIgnoresConditionsIsLimited() async throws {
        let server = FakeWebDAVServer(quirks: .init(honorsConditions: false))
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server, sleep: Self.noSleep)
        #expect(profile.usableETags)
        #expect(!profile.conditionalMatch && !profile.conditionalCreate)
        #expect(profile.isLimited && profile.protection == .partial)
        #expect(!profile.capabilities.contains(.conditionalWrite))
    }

    @Test func probeOfAServerWithoutETagsIsLimited() async throws {
        let server = FakeWebDAVServer(quirks: .init(etags: false, honorsConditions: false, putReturnsETag: false))
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server, sleep: Self.noSleep)
        #expect(!profile.usableETags)
        #expect(profile.isLimited && profile.protection == .no)
    }

    @Test func probeDetectsNote62dFromOptionsHeaders() async throws {
        let server = FakeWebDAVServer(
            quirks: .init(extraOptionsHeaders: [
                "X-Note62-Server": "note62d/1.2", "X-Note62-Features": "changes, Notify",
            ]))
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server, sleep: Self.noSleep)
        #expect(profile.note62d == Note62dInfo(version: "1.2", features: ["changes", "notify"]))
        let plain = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: FakeWebDAVServer(),
            sleep: Self.noSleep)
        #expect(plain.note62d == nil)
    }

    @Test func profileSurvivesTheAccountStorage() throws {
        var profile = WebDAVServerProfile()
        profile.usableETags = true
        profile.note62d = Note62dInfo(version: "1", features: ["changes"])
        let decoded = try JSONDecoder().decode(WebDAVServerProfile.self, from: JSONEncoder().encode(profile))
        #expect(decoded == profile)
    }

    // MARK: Contract

    @Test func contractOnAFullServer() async throws {
        try await runAdapterContract(try await makeAdapter(FakeWebDAVServer()))
    }

    @Test func contractOnAServerWithoutConditions() async throws {
        try await runAdapterContract(try await makeAdapter(FakeWebDAVServer(quirks: .init(honorsConditions: false))))
    }

    @Test func contractOnAServerWithoutETags() async throws {
        let server = FakeWebDAVServer(quirks: .init(etags: false, honorsConditions: false, putReturnsETag: false))
        try await runAdapterContract(try await makeAdapter(server))
    }

    @Test func contractOfTheInMemoryAdapterIsTheSame() async throws {
        try await runAdapterContract(InMemorySyncAdapter(server: InMemoryRemoteServer()))
    }

    // MARK: Requests

    @Test func conditionsAreSentAsHeaders() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await makeAdapter(server)
        let created = try await adapter.write("a.md", data: Data("1".utf8), condition: .createOnly)
        _ = try await adapter.write("a.md", data: Data("2".utf8), condition: .matches(version: created.version))
        let puts = server.recordedRequests().filter { $0.method == "PUT" && $0.url.lastPathComponent == "a.md" }
        #expect(puts.count == 2)
        #expect(puts[0].headers["If-None-Match"] == "*")
        #expect(puts[1].headers["If-Match"] == created.version)
    }

    @Test func listingSendsAnExplicitDepthAndNeverInfinity() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await makeAdapter(server)
        _ = try await adapter.write("A/B/c.md", data: Data("x".utf8), condition: .createOnly)
        _ = try await adapter.list(since: nil)
        let listing = server.recordedRequests().suffix(3)
        #expect(listing.allSatisfy { $0.method == "PROPFIND" && $0.headers["Depth"] == "1" })
        #expect(
            listing.map(\.url.absoluteString) == [
                "http://fake.test/dav/vault/", "http://fake.test/dav/vault/A/", "http://fake.test/dav/vault/A/B/",
            ])
    }

    @Test func foldersAreSentWithATrailingSlashAndMoveHasOverwriteF() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await makeAdapter(server)
        _ = try await adapter.write("A/b.md", data: Data("x".utf8), condition: .createOnly)
        _ = try await adapter.move(from: "A/b.md", to: "C/D/b.md")
        let requests = server.recordedRequests()
        #expect(requests.filter { $0.method == "MKCOL" }.allSatisfy { $0.url.absoluteString.hasSuffix("/") })
        let move = try #require(requests.first { $0.method == "MOVE" })
        #expect(move.headers["Overwrite"] == "F")
        #expect(move.headers["Destination"] == "http://fake.test/dav/vault/C/D/b.md")
    }

    @Test func removingANameNotInNFCDeletesItAsTheServerSpellsIt() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await makeAdapter(server)
        try await adapter.createFolder("Notes")
        _ = try await server.send(
            WebDAVRequest(
                method: "PUT", url: URL(string: "http://fake.test/dav/vault/Notes/Cafe%CC%81.md")!, body: Data("x".utf8)
            ))
        try await adapter.removeUnaddressableName(ListingIssue(kind: .nameNotNFC, name: "Notes/Cafe\u{301}.md"))
        let delete = try #require(server.recordedRequests().last { $0.method == "DELETE" })
        // The decomposed e (U+0065 U+0301), not the composed one (U+00E9).
        #expect(delete.url.absoluteString.hasSuffix("/vault/Notes/Cafe%CC%81.md"))
        await #expect(throws: SyncAdapterError.self) {
            try await adapter.removeUnaddressableName(ListingIssue(kind: .duplicateName, name: "a.md"))
        }
    }

    @Test func listingSkipsExcludedFoldersAndReportsNamesThatAreNotNFC() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await makeAdapter(server)
        _ = try await adapter.write(".git/config", data: Data("x".utf8), condition: .createOnly)
        _ = try await adapter.write("fine.md", data: Data("x".utf8), condition: .createOnly)
        _ = try await adapter.write("cafe\u{301}.md", data: Data("x".utf8), condition: .createOnly)
        // The adapter sends NFC, so the fake stored the composed name; add a decomposed one the way another client could.
        _ = try await server.send(
            WebDAVRequest(
                method: "PUT", url: URL(string: "http://fake.test/dav/vault/cafe%CC%81%202.md")!, body: Data("y".utf8)))
        let listing = try await adapter.list(since: nil)
        #expect(listing.entries.map(\.path) == ["café.md", "fine.md"])
        #expect(await adapter.listingIssues() == ["name not in NFC on the server: cafe\u{301} 2.md"])
        let problems = await adapter.listingProblems()
        #expect(problems == [ListingIssue(kind: .nameNotNFC, name: "cafe\u{301} 2.md")])
    }

    /// Answers the listing of the vault folder with fixed files, everything else is the fake server's: the fake keeps
    /// names as Swift strings, which cannot hold a composed and a decomposed spelling of one name apart.
    private struct CannedRootListing: WebDAVTransport {
        let base: FakeWebDAVServer
        let hrefs: [String]
        func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
            guard request.method == "PROPFIND", request.url == WebDAVAdapterTests.baseURL else {
                return try await base.send(request)
            }
            var xml = "<?xml version=\"1.0\"?><D:multistatus xmlns:D=\"DAV:\">"
            xml += "<D:response><D:href>/dav/vault/</D:href><D:propstat><D:prop>"
            xml += "<D:resourcetype><D:collection/></D:resourcetype></D:prop>"
            xml += "<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
            for href in hrefs {
                xml += "<D:response><D:href>\(href)</D:href><D:propstat><D:prop><D:resourcetype/>"
                xml += "<D:getetag>\"e\"</D:getetag><D:getcontentlength>1</D:getcontentlength></D:prop>"
                xml += "<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
            }
            return WebDAVResponse(
                status: 207, headers: ["content-type": "application/xml"], body: Data((xml + "</D:multistatus>").utf8))
        }
    }

    @Test(arguments: [
        ["/dav/vault/caf%C3%A9.md", "/dav/vault/cafe%CC%81.md"],
        ["/dav/vault/cafe%CC%81.md", "/dav/vault/caf%C3%A9.md"],
    ])
    func aNameInAnotherNormalizationSaysWhichSynchronizedFileItCollidesWith(hrefs: [String]) async throws {
        let server = FakeWebDAVServer()
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server, sleep: Self.noSleep)
        let adapter = WebDAVAdapter(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), profile: profile,
            transport: CannedRootListing(base: server, hrefs: hrefs), sleep: Self.noSleep)
        let listing = try await adapter.list(since: nil)
        #expect(listing.entries.map(\.path) == ["caf\u{E9}.md"])
        let problems = await adapter.listingProblems()
        #expect(problems == [ListingIssue(kind: .nameNotNFC, name: "cafe\u{301}.md", collidesWith: "caf\u{E9}.md")])
        // `==` of strings ignores the normalization: look at the scalars.
        let issue = try #require(problems.first)
        #expect(issue.name.unicodeScalars.count == 5 + 3)
        #expect(issue.collidesWith?.unicodeScalars.count == 4 + 3)
    }

    // MARK: Limited mode and weak ETags

    @Test func versionsOfAServerWithoutETagsComeFromTimeAndSize() async throws {
        let server = FakeWebDAVServer(quirks: .init(etags: false, honorsConditions: false, putReturnsETag: false))
        let adapter = try await makeAdapter(server)
        let info = try await adapter.write("a.md", data: Data("12345".utf8), condition: .createOnly)
        #expect(info.version.hasPrefix("lm:") && info.version.hasSuffix("|5"))
        #expect(!adapter.capabilities.contains(.conditionalWrite))
        let requests = server.recordedRequests().filter { $0.method == "PUT" && $0.url.lastPathComponent == "a.md" }
        #expect(requests.allSatisfy { $0.headers["If-Match"] == nil && $0.headers["If-None-Match"] == nil })
    }

    @Test func weakETagIsSentStrongAndRetriedAfterASecond() async throws {
        let server = FakeWebDAVServer(quirks: .init(weakETagsForFreshFiles: true))
        let sleeps = SleepRecorder()
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server,
            sleep: { server.advanceClock(Int($0.rounded(.up))) })
        let adapter = WebDAVAdapter(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), profile: profile, transport: server,
            sleep: { seconds in
                sleeps.add(seconds)
                server.advanceClock(2)
            })
        let created = try await adapter.write("a.md", data: Data("1".utf8), condition: .createOnly)
        #expect(created.version.hasPrefix("W/"))  // changed in this very second
        // The weak version is sent in strong form, the server refuses it while the file is fresh, the adapter
        // waits out the second and retries with the then strong version.
        let second = try await adapter.write(
            "a.md", data: Data("2".utf8), condition: .matches(version: created.version))
        #expect(try await adapter.read("a.md").data == Data("2".utf8))
        #expect(!second.version.isEmpty)
        let fresh = try await adapter.write("b.md", data: Data("1".utf8), condition: .createOnly)
        _ = try await adapter.write("b.md", data: Data("2".utf8), condition: .matches(version: fresh.version))
        #expect(sleeps.values == [1.5, 1.5])
        #expect(try await adapter.read("b.md").data == Data("2".utf8))
    }

    @Test func realConflictIsNotRetriedAway() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await makeAdapter(server)
        let created = try await adapter.write("a.md", data: Data("1".utf8), condition: .createOnly)
        _ = try await adapter.write(
            "a.md", data: Data("other client".utf8), condition: .matches(version: created.version))
        await #expect(throws: SyncAdapterError.preconditionFailed("a.md")) {
            try await adapter.write("a.md", data: Data("mine".utf8), condition: .matches(version: created.version))
        }
        #expect(try await adapter.read("a.md").data == Data("other client".utf8))
    }

    // MARK: Credentials and errors

    @Test func basicAndBearerAuthorizationAreSent() async throws {
        let basic = FakeWebDAVServer(
            quirks: .init(requiredAuthorization: "Basic " + Data("me:s3cret".utf8).base64EncodedString()))
        let provider = StaticCredentialProvider(.basic(user: "me", password: "s3cret"))
        let adapter = try await makeAdapter(basic, credentials: provider)
        _ = try await adapter.write("a.md", data: Data("1".utf8), condition: .createOnly)

        let bearer = FakeWebDAVServer(quirks: .init(requiredAuthorization: "Bearer tok-123"))
        let tokenAdapter = try await makeAdapter(
            bearer, credentials: StaticCredentialProvider(.bearer(token: "tok-123")))
        #expect(try await tokenAdapter.list(since: nil).entries.isEmpty)
    }

    @Test func wrongPasswordIsAnAuthenticationErrorWithoutTheSecret() async throws {
        let server = FakeWebDAVServer(quirks: .init(requiredAuthorization: "Basic right"))
        let provider = StaticCredentialProvider(.basic(user: "me", password: "s3cret-password"))
        do {
            _ = try await WebDAVAdapter.probe(
                baseURL: Self.baseURL, credentials: provider, transport: server, sleep: Self.noSleep)
            Issue.record("the probe should have failed")
        } catch {
            #expect(error as? SyncAdapterError == .unauthorized)
            #expect(!"\(error)".contains("s3cret"))
        }
    }

    @Test func credentialsNeverShowInDescriptions() {
        let credentials: [WebDAVCredential] = [.basic(user: "me", password: "s3cret"), .bearer(token: "tok-123")]
        for credential in credentials {
            let text = "\(credential) \(String(reflecting: credential)) \(String(describing: credential))"
            #expect(!text.contains("s3cret") && !text.contains("tok-123"))
        }
        #expect("\(credentials[0])".contains("me"))
    }

    @Test func identifierHasNoCredentials() async throws {
        let profile = WebDAVServerProfile()
        let adapter = WebDAVAdapter(
            baseURL: URL(string: "https://me:s3cret@host/dav/")!, credentials: StaticCredentialProvider(nil),
            profile: profile, transport: FakeWebDAVServer())
        #expect(adapter.identifier == "https://host/dav/")
    }

    @Test func serverErrorsAndLostConnectionsAreClassified() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await makeAdapter(server)
        server.failBefore = { $0.method == "GET" }
        await #expect(throws: SyncAdapterError.network("fake network failure")) { try await adapter.read("a.md") }
        server.failBefore = nil
        await #expect(throws: SyncAdapterError.notFound("a.md")) { try await adapter.read("a.md") }
        let missingRoot = WebDAVAdapter(
            baseURL: URL(string: "http://fake.test/elsewhere/")!, credentials: StaticCredentialProvider(nil),
            profile: WebDAVServerProfile(), transport: server)
        await #expect(throws: SyncAdapterError.notFound("root folder")) { try await missingRoot.list(since: nil) }
    }

    // MARK: Engine over WebDAV

    @Test func twoDevicesConvergeThroughWebDAV() async throws {
        let server = FakeWebDAVServer()
        let clock = TestClock()
        let first = TestDevice(
            "Mac", clock: clock, adapter: try await makeAdapter(server), hooks: AdapterHooks())
        let second = TestDevice(
            "Phone", clock: clock, adapter: try await makeAdapter(server), hooks: AdapterHooks())
        await first.edit("Notes/a.md", "1\n2\n3\n4\n5\n")
        try await first.sync()
        try await second.sync()
        await first.edit("Notes/a.md", "ONE\n2\n3\n4\n5\n")
        await second.edit("Notes/a.md", "1\n2\n3\n4\nFIVE\n")
        try await first.sync()
        let report = try await second.sync()
        #expect(report.merged == ["Notes/a.md"])
        try await first.sync()
        #expect(await first.local.text("Notes/a.md") == "ONE\n2\n3\n4\nFIVE\n")
        #expect(await second.local.text("Notes/a.md") == "ONE\n2\n3\n4\nFIVE\n")

        await first.local.remove("Notes/a.md")
        await first.edit("Moved/a.md", "ONE\n2\n3\n4\nFIVE\n")
        let moved = try await first.sync()
        #expect(moved.moved == [.init(from: "Notes/a.md", to: "Moved/a.md", wasUploaded: true)])
        try await second.sync()
        #expect(await second.local.paths() == ["Moved/a.md"])
        #expect(server.filePaths() == ["Moved/a.md"])
    }

    @Test func lostAnswerOfAPutIsRecoveredOnAnyServer() async throws {
        for quirks in [FakeWebDAVServer.Quirks(), .init(etags: false, honorsConditions: false, putReturnsETag: false)] {
            let server = FakeWebDAVServer(quirks: quirks)
            let clock = TestClock()
            let device = TestDevice("Mac", clock: clock, adapter: try await makeAdapter(server), hooks: AdapterHooks())
            await device.edit("a.md", "data\n")
            let attempts = AttemptCounter()
            server.failBefore = { request in request.method == "PUT" && attempts.next() == 1 }
            await #expect(throws: SyncAdapterError.self) { try await device.sync() }
            server.failBefore = nil
            let report = try await device.sync()
            #expect(report.conflicts.isEmpty)
            #expect(server.fileData("a.md") == Data("data\n".utf8))
        }
    }

    // MARK: Fuzz over WebDAV

    @Test func fuzzWithWebDAVAdapterAgainstTheInProcessServer() async throws {
        let seeds = Int(ProcessInfo.processInfo.environment["SYNCKIT_FUZZ_SEEDS"] ?? "") ?? 15
        for seed in 1...UInt64(seeds) {
            let clock = TestClock()
            var quirks = FakeWebDAVServer.Quirks()
            switch seed % 4 {
            case 0: quirks.honorsConditions = false
            case 1: quirks.sizeAndSecondETags = true  // same size and second, same ETag
            case 2: quirks.sizeAndSecondETags = true
            default: break
            }
            let server = FakeWebDAVServer(quirks: quirks, clock: clock)
            let profile = try await WebDAVAdapter.probe(
                baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server,
                sleep: { clock.advance(by: $0) })
            let endpoint = WebDAVEndpoint(
                baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server, profile: profile)
            let scenario = FuzzScenario(
                seed: seed, steps: 70, backend: WebDAVFuzzBackend(endpoint: endpoint), clock: clock)
            let violations = await scenario.run()
            if !violations.isEmpty {
                let trace = scenario.ledger.trace.suffix(80).joined(separator: "\n")
                Issue.record(
                    Comment(
                        rawValue:
                            "webdav fuzz seed \(seed) (unreliable ETags: \(profile.unreliableETags)): "
                            + violations.joined(separator: "\n") + "\n" + trace))
                return
            }
        }
    }
}

final class SleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TimeInterval] = []

    func add(_ value: TimeInterval) {
        lock.lock()
        items.append(value)
        lock.unlock()
    }

    var values: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}
