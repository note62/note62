import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

/// The network of the tests: answers from a table and never touches the internet.
private final class FakeNetwork: RemoteImageTransport, @unchecked Sendable {
    private let replies: [String: Data]
    private let slow: Set<String>
    private let lock = NSLock()
    private var asked: [String] = []
    /// What happens to the vault while a picture is on its way.
    var onFetch: (@MainActor @Sendable () async -> Void)?

    init(_ replies: [String: Data] = [:], slow: Set<String> = []) {
        self.replies = replies
        self.slow = slow
    }

    var requests: [String] { lock.withLock { asked } }

    func fetch(_ url: URL) async throws -> RemoteImageResponse {
        lock.withLock { asked.append(url.absoluteString) }
        await onFetch?()
        if slow.contains(url.absoluteString) { try await Task.sleep(for: .seconds(60)) }
        guard let data = replies[url.absoluteString] else { throw URLError(.notConnectedToInternet) }
        return RemoteImageResponse(
            data: data, mimeType: data.starts(with: Data("<html".utf8)) ? "text/html" : "image/png")
    }
}

/// The article of a shared page and its pictures (#1560). The pages and pictures are made up.
@MainActor @Suite struct ArticlePicturesTests {
    private func clip(_ article: String) -> ShareClip {
        ShareClip(url: "https://example.com/garden", title: "Garden", article: article, captured: Date())
    }

    private func start() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        return (folder, try await makeSession(folder))
    }

    private func text(_ path: String, in folder: TempFolder) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    private func attachments(in folder: TempFolder) -> [String] {
        (try? FileManager.default.contentsOfDirectory(
            atPath: folder.url.path + "/Resources/WebClips/attachments")) ?? []
    }

    @Test func picturesBecomeAttachmentsAndOneThatFailsStaysALink() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let network = FakeNetwork(["https://e.com/bed.png": png, "https://e.com/page": Data("<html>".utf8)])
        let article =
            "Text\n\n![Bed](https://e.com/bed.png) ![Gone](https://e.com/gone.png) ![Page](https://e.com/page)\n\n"
            + "![Again](https://e.com/bed.png) ![Old](http://e.com/old.png)"
        let path = try await session.captureWebClip(
            clip(article), id: "a", pictures: ArticlePictures(transport: network))
        let note = try text(path, in: folder)
        let stored = try #require(attachments(in: folder).first)
        #expect(attachments(in: folder).count == 1)
        #expect(stored.hasPrefix("bed-"))
        #expect(note.contains("![Bed](attachments/\(stored)) ![Gone](https://e.com/gone.png)"))
        #expect(note.contains("![Page](https://e.com/page)"))
        #expect(note.contains("![Again](attachments/\(stored)) ![Old](http://e.com/old.png)"))
        // Each address once, and never one without encryption.
        #expect(network.requests.sorted() == ["https://e.com/bed.png", "https://e.com/gone.png", "https://e.com/page"])
        #expect(session.attachmentFailure == nil)
    }

    @Test func offlineTheNoteIsWrittenWithLinks() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let path = try await session.captureWebClip(
            clip("![Bed](https://e.com/bed.png)"), id: "a", pictures: ArticlePictures(transport: FakeNetwork()))
        #expect(try text(path, in: folder).contains("![Bed](https://e.com/bed.png)"))
        #expect(attachments(in: folder).isEmpty)
    }

    @Test func theLimitsOfNumberAndSizeHold() async throws {
        let small = Data(repeating: 1, count: 10)
        let network = FakeNetwork([
            "https://e.com/0": Data(count: 100), "https://e.com/1": small, "https://e.com/2": small,
        ])
        let pictures = ArticlePictures(limits: .init(count: 3, size: 50, totalSize: 15), transport: network)
        let found = try await pictures.download(of: (0..<9).map { "![](https://e.com/\($0))" }.joined(separator: "\n"))
        #expect(network.requests.count == 3)
        #expect(found.count == 1)
        #expect(found["https://e.com/0"] == nil)
    }

    @Test func whatIsNotHereInTimeStaysALink() async throws {
        let network = FakeNetwork(["https://e.com/a": png], slow: ["https://e.com/b"])
        let pictures = ArticlePictures(limits: .init(time: .milliseconds(300)), transport: network)
        let found = try await pictures.download(of: "![](https://e.com/a) ![](https://e.com/b)")
        #expect(Array(found.keys) == ["https://e.com/a"])
    }

    @Test func aCancelledRunWritesNoNote() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let network = FakeNetwork(slow: ["https://e.com/b"])
        let clip = clip("![](https://e.com/b)")
        let run = Task {
            try await session.captureWebClip(clip, id: "a", pictures: ArticlePictures(transport: network))
        }
        #expect(await eventually { !network.requests.isEmpty })
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(!folder.exists("Resources/WebClips/Garden.md"))
    }

    @Test func aRunAfterAnInterruptedOneMakesNoSecondCopy() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let network = FakeNetwork(["https://e.com/bed.png": png])
        let shared = clip("![Bed](https://e.com/bed.png)")
        let path = try await session.captureWebClip(shared, id: "a", pictures: ArticlePictures(transport: network))
        // The app ended between the picture and the note.
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(path))
        let again = try await session.captureWebClip(shared, id: "a", pictures: ArticlePictures(transport: network))
        #expect(attachments(in: folder).count == 1)
        #expect(try text(again, in: folder).contains("](attachments/bed-"))
        // The note is there: neither a second one, nor a request.
        let asked = network.requests.count
        #expect(
            try await session.captureWebClip(shared, id: "a", pictures: ArticlePictures(transport: network)) == again)
        #expect(network.requests.count == asked)
    }

    @Test func thePlaceOfAPhotoIsRemovedOrThePictureStaysALink() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let network = FakeNetwork([
            "https://e.com/a.jpg": try SyntheticPhoto.data(.jpeg), "https://e.com/b.gif": try SyntheticPhoto.data(.gif),
        ])
        let path = try await session.captureWebClip(
            clip("![A](https://e.com/a.jpg)\n\n![B](https://e.com/b.gif)"), id: "a",
            pictures: ArticlePictures(transport: network))
        let stored = try #require(attachments(in: folder).first)
        #expect(attachments(in: folder).count == 1)
        let data = try Data(
            contentsOf: folder.url.appendingPathComponent("Resources/WebClips/attachments/" + stored))
        #expect(SyntheticPhoto.places(in: data) == [])
        #expect(try text(path, in: folder).contains("![B](https://e.com/b.gif)"))
        #expect(session.attachmentFailure == nil)
    }

    @Test func aPictureThatCannotBeStoredIsTriedOnce() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        // The place of a GIF cannot be removed, so it is never stored; every try asks for the time once.
        let address = "https://e.com/b.gif"
        let picture = RemoteImageResponse(data: try SyntheticPhoto.data(.gif), mimeType: "image/gif")
        let article = Array(repeating: "![B](\(address))", count: 5).joined(separator: "\n\n")
        var tries = 0
        session.now = {
            tries += 1
            return Date()
        }
        let written = session.storeArticlePictures(
            [address: picture], of: article, since: Date(), note: "Resources/WebClips/Garden.md")
        #expect(written == article)
        #expect(tries == 1)
        #expect(attachments(in: folder).isEmpty)
    }

    // MARK: - Protected folder

    private func lockable() async throws -> (TempFolder, VaultSession) {
        let folder = try lockNotesFolder()
        try folder.write("Private/Kept.md", "# Kept\n")
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return (folder, session)
    }

    private func sharedToPrivate(_ session: VaultSession) -> ShareClip {
        var shared = clip("synthetic-article ![Bed](https://e.com/bed.png)")
        shared.place = .folder("Private")
        shared.vault = session.vault.id
        return shared
    }

    @Test func aProtectedFolderGetsAnEncryptedNoteAndNoRequestIsMade() async throws {
        let (folder, session) = try await lockable()
        defer { session.stop() }
        let shared = sharedToPrivate(session)
        _ = try await session.lockFolder("Private")
        let network = FakeNetwork(["https://e.com/bed.png": png])
        let path = try await session.captureWebClip(shared, id: "a", pictures: ArticlePictures(transport: network))
        #expect(path.hasSuffix(".n62lock"))
        #expect(network.requests.isEmpty)
        #expect(!folder.exists("Private/attachments"))
        #expect(filesContaining("synthetic-article", below: folder.url).isEmpty)
    }

    @Test func aFolderProtectedDuringTheDownloadGetsNothingReadable() async throws {
        let (folder, session) = try await lockable()
        defer { session.stop() }
        let shared = sharedToPrivate(session)
        let network = FakeNetwork(["https://e.com/bed.png": png])
        network.onFetch = { _ = try? await session.lockFolder("Private") }
        let path = try await session.captureWebClip(shared, id: "a", pictures: ArticlePictures(transport: network))
        #expect(network.requests.count == 1)
        #expect(path.hasSuffix(".n62lock"))
        #expect(!folder.exists("Private/attachments"))
        #expect(filesContaining("synthetic-article", below: folder.url).isEmpty)
    }
}

/// Which addresses of a page the app asks (#1560). Nothing is resolved: the answers of the DNS are given.
@Suite struct PublicHostTests {
    private func allows(_ address: String, _ answer: [PublicHost.IPAddress] = [.v4([93, 184, 215, 14])]) async -> Bool {
        guard let url = URL(string: address) else { return false }
        return await PublicHost.allows(url, resolve: { _ in answer })
    }

    @Test func onlyHTTPSOnAPublicNameIsAsked() async {
        #expect(await allows("https://example.com/a.png"))
        for address in [
            "http://example.com/a.png", "file:///a.png", "note62://vault/a.png", "https://localhost/a",
            "https://printer.local/a", "https://PRINTER.LOCAL./a", "https://nas.home.arpa/a",
            "https://me@example.com/a",
        ] {
            #expect(await !allows(address), "\(address)")
        }
    }

    @Test func oneAddressInTheLocalNetworkIsEnoughToRefuse() async {
        #expect(await !allows("https://example.com/", [.v4([93, 184, 215, 14]), .v4([192, 168, 1, 1])]))
        #expect(await !allows("https://example.com/", []))
    }

    @Test(
        arguments: [
            [0, 0, 0, 0], [10, 1, 2, 3], [100, 64, 0, 1], [127, 0, 0, 1], [169, 254, 1, 1], [172, 16, 0, 1],
            [172, 31, 255, 1], [192, 0, 0, 1], [192, 168, 0, 1], [198, 18, 0, 1], [224, 0, 0, 1], [255, 255, 255, 255],
        ] as [[UInt8]])
    func anAddressOfNoPublicHostIsRefusedInEveryForm(bytes: [UInt8]) {
        let mapped: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF] + bytes
        let nat64: [UInt8] = [0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0] + bytes
        let sixToFour: [UInt8] = [0x20, 0x02] + bytes + [UInt8](repeating: 0, count: 10)
        #expect(!PublicHost.isPublic(.v4(bytes)))
        #expect([mapped, nat64, sixToFour].allSatisfy { !PublicHost.isPublic(.v6($0)) })
    }

    @Test func addressesOfIPv6() {
        func address(_ start: [UInt8], end: UInt8 = 1) -> PublicHost.IPAddress {
            .v6(start + [UInt8](repeating: 0, count: 15 - start.count) + [end])
        }
        #expect(PublicHost.isPublic(address([0x26, 0x06, 0x47])))
        #expect(PublicHost.isPublic(.v6([0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0, 93, 184, 215, 14])))
        for start: [UInt8] in [[], [0xFE, 0x80], [0xFC], [0xFD, 0x12], [0xFF, 0x02], [0x20, 0x01, 0, 0]] {
            #expect(!PublicHost.isPublic(address(start)))
        }
    }

    @Test func aLiteralAddressResolvesToItself() async {
        #expect(await PublicHost.resolve("127.0.0.1") == [.v4([127, 0, 0, 1])])
        #expect(await PublicHost.resolve("::1") == [.v6([UInt8](repeating: 0, count: 15) + [1])])
        for address in ["https://192.168.1.1/a.png", "https://[::1]/a", "https://2130706433/a", "https://0x7f.1/a"] {
            guard let url = URL(string: address) else { continue }
            #expect(await !PublicHost.allows(url), "\(address)")
        }
    }

    @Test func aRedirectIsFollowedOnlyToAnAllowedAddress() async throws {
        let start = try #require(URL(string: "https://example.com/a"))
        let response = try #require(HTTPURLResponse(url: start, statusCode: 302, httpVersion: nil, headerFields: nil))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let redirects = RedirectGuard { $0.host() == "example.com" }
        for (target, isFollowed) in [("https://example.com/b", true), ("https://192.168.1.1/b", false)] {
            let request = URLRequest(url: try #require(URL(string: target)))
            let next = await redirects.urlSession(
                session, task: session.dataTask(with: start), willPerformHTTPRedirection: response, newRequest: request)
            #expect((next != nil) == isFollowed)
        }
    }
}
