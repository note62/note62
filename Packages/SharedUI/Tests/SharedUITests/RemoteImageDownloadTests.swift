import EditorKit
import Foundation
import MarkdownKit
import Testing
import VaultKit

@testable import SharedUI

private let moment: Date = {
    var parts = DateComponents()
    parts.year = 2026
    parts.month = 12
    parts.day = 20
    parts.hour = 9
    parts.minute = 5
    return Calendar.gregorianLocal.date(from: parts) ?? Date()
}()

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 4, 5, 6])
private let webp = Data("RIFF".utf8) + Data([1, 0, 0, 0]) + Data("WEBPVP8 ".utf8)

/// The network of the tests: answers from a table, counts the requests, never touches the internet.
private final class FakeTransport: RemoteImageTransport, @unchecked Sendable {
    enum Reply {
        case response(Data, mimeType: String?)
        case failure
    }
    private let replies: [String: Reply]
    private let lock = NSLock()
    private var requested: [String] = []
    /// Called when a request arrives: what happens to the vault while the image is on its way.
    var onFetch: (@Sendable () -> Void)?
    init(_ replies: [String: Reply]) { self.replies = replies }
    var requests: [String] { lock.withLock { requested } }

    func fetch(_ url: URL) async throws -> RemoteImageResponse {
        lock.withLock { requested.append(url.absoluteString) }
        onFetch?()
        switch replies[url.absoluteString] {
        case .response(let data, let mimeType): return RemoteImageResponse(data: data, mimeType: mimeType)
        case .failure, nil: throw URLError(.cannotConnectToHost)
        }
    }
}

@Suite struct RemoteImageFormatTests {
    @Test func theTypeComesFromTheFirstBytesBeforeTheServerSays() {
        #expect(RemoteImageFormat.fileExtension(for: png, mimeType: "image/jpeg") == "png")
        #expect(RemoteImageFormat.fileExtension(for: jpeg, mimeType: nil) == "jpg")
        #expect(RemoteImageFormat.fileExtension(for: webp, mimeType: "image/png") == "webp")
        #expect(RemoteImageFormat.fileExtension(for: Data("GIF89a....".utf8), mimeType: nil) == "gif")
        #expect(RemoteImageFormat.fileExtension(for: Data("<svg xmlns=''></svg>".utf8), mimeType: nil) == "svg")
    }

    @Test func theServerTypeIsUsedWhenTheBytesAreUnknown() {
        let bytes = Data([9, 9, 9, 9])
        #expect(RemoteImageFormat.fileExtension(for: bytes, mimeType: "image/avif") == "avif")
        #expect(RemoteImageFormat.fileExtension(for: bytes, mimeType: "image/JPEG; charset=x") == "jpg")
        #expect(RemoteImageFormat.fileExtension(for: bytes, mimeType: "text/html") == nil)
        #expect(RemoteImageFormat.fileExtension(for: bytes, mimeType: nil) == nil)
    }

    @Test func theNameComesFromTheAddress() {
        #expect(RemoteImageFormat.baseName(of: URL(string: "https://e.com/a/photo.png?x=1")!) == "photo")
        #expect(RemoteImageFormat.baseName(of: URL(string: "https://e.com/a/My%20pic.jpeg")!) == "My pic")
        #expect(RemoteImageFormat.baseName(of: URL(string: "https://e.com/")!) == "e.com")
        #expect(RemoteImageFormat.baseName(of: URL(string: "https://e.com/a/[x]#.png")!) == "x")
    }
}

@MainActor @Suite struct RemoteImageDownloadTests {
    private let note = "Projects/Clip.md"

    private func open(_ text: String) async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write(note, text)
        let session = try await makeSession(folder)
        session.now = { moment }
        session.open(note)
        #expect(await eventually { session.openNote?.path == note })
        return (folder, session)
    }

    @Test func imagesAreStoredAsAttachmentsAndTheLinksPointToThem() async throws {
        let text = "# Clip\n😀 ![a](https://e.com/pic/photo.png \"t\")\n<img src='https://e.com/x.jpg' width=3>\nend\n"
        let (folder, session) = try await open(text)
        defer { session.stop() }
        let transport = FakeTransport([
            "https://e.com/pic/photo.png": .response(png, mimeType: "image/png"),
            "https://e.com/x.jpg": .response(jpeg, mimeType: "image/jpeg"),
        ])
        let result = await session.downloadRemoteImages(inNote: note, transport: transport)
        // the preview resolves the vault files of Markdown images only: an HTML image keeps its address
        #expect(result == RemoteImageDownloadResult(total: 2, downloaded: 1))
        let expected =
            "# Clip\n😀 ![a](attachments/photo-2026-12-20-0905.png \"t\")\n<img src='https://e.com/x.jpg' width=3>\nend\n"
        #expect(session.openNote?.editor.text == withID(expected, path: note))
        let file = folder.url.appendingPathComponent("Projects/attachments/photo-2026-12-20-0905.png")
        let stored = try Data(contentsOf: file)
        #expect(stored == png)
        #expect(transport.requests == ["https://e.com/pic/photo.png"])
    }

    @Test func theRealTypeGivesTheExtensionWhenAPngAddressServesWebP() async throws {
        let (folder, session) = try await open("![](https://e.com/cover.png)\n")
        defer { session.stop() }
        let transport = FakeTransport(["https://e.com/cover.png": .response(webp, mimeType: "image/webp")])
        let result = await session.downloadRemoteImages(inNote: note, transport: transport)
        #expect(result.downloaded == 1)
        #expect(session.openNote?.editor.text == withID("![](attachments/cover-2026-12-20-0905.webp)\n", path: note))
        #expect(
            FileManager.default.fileExists(
                atPath: folder.url.appendingPathComponent("Projects/attachments/cover-2026-12-20-0905.webp").path))
    }

    @Test func aFailedImageKeepsItsLinkAndLeavesNoFile() async throws {
        let text = "![a](https://e.com/a.png) ![b](https://e.com/b.png) ![c](https://e.com/c.png)\n"
        let (folder, session) = try await open(text)
        defer { session.stop() }
        let transport = FakeTransport([
            "https://e.com/a.png": .response(png, mimeType: "image/png"),
            "https://e.com/b.png": .failure,
            "https://e.com/c.png": .response(Data("<html>404</html>".utf8), mimeType: "text/html"),
        ])
        let result = await session.downloadRemoteImages(inNote: note, transport: transport)
        #expect(result == RemoteImageDownloadResult(total: 3, downloaded: 1))
        #expect(
            session.openNote?.editor.text
                == withID(
                    "![a](attachments/a-2026-12-20-0905.png) ![b](https://e.com/b.png) ![c](https://e.com/c.png)\n",
                    path: note))
        let files = try FileManager.default.contentsOfDirectory(
            atPath: folder.url.appendingPathComponent("Projects/attachments").path)
        #expect(files == ["a-2026-12-20-0905.png"])
    }

    @Test func anImageOverTheLimitIsRefused() async throws {
        let (folder, session) = try await open("![](https://e.com/big.png)\n")
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let transport = FakeTransport(["https://e.com/big.png": .response(png, mimeType: "image/png")])
        let result = await session.downloadRemoteImages(inNote: note, transport: transport, maxSize: png.count - 1)
        #expect(result == RemoteImageDownloadResult(total: 1, downloaded: 0))
        #expect(session.openNote?.editor.text == withID("![](https://e.com/big.png)\n", path: note))
    }

    @Test func oneAddressUsedTwiceIsFetchedOnceAndStoredOnce() async throws {
        let (folder, session) = try await open("![](https://e.com/a.png)\n\n<img src=\"https://e.com/a.png\">\n")
        defer { session.stop() }
        let transport = FakeTransport(["https://e.com/a.png": .response(png, mimeType: "image/png")])
        let result = await session.downloadRemoteImages(inNote: note, transport: transport)
        #expect(result == RemoteImageDownloadResult(total: 1, downloaded: 1))
        #expect(transport.requests == ["https://e.com/a.png"])
        #expect(
            session.openNote?.editor.text
                == withID("![](attachments/a-2026-12-20-0905.png)\n\n<img src=\"https://e.com/a.png\">\n", path: note))
        let files = try FileManager.default.contentsOfDirectory(
            atPath: folder.url.appendingPathComponent("Projects/attachments").path)
        #expect(files.count == 1)
    }

    @Test func nothingIsStoredWhenTheNoteIsGoneWhenTheImageArrives() async throws {
        let folder = try TempFolder()
        try folder.write(note, "![](https://e.com/a.png)\n")
        let session = try await makeSession(folder)
        session.now = { moment }
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let transport = FakeTransport(["https://e.com/a.png": .response(png, mimeType: "image/png")])
        let file = folder.url.appendingPathComponent(note)
        // the note is protected (the plain file is replaced) or removed while the image is on its way
        transport.onFetch = { try? FileManager.default.removeItem(at: file) }
        let result = await session.downloadRemoteImages(inNote: note, transport: transport)
        #expect(result == RemoteImageDownloadResult(total: 1, downloaded: 0))
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Projects/attachments").path))
    }

    @Test func anImageWhoseDestinationLiesOnAnotherLineIsDownloadedToo() async throws {
        let (folder, session) = try await open("![p](\nhttps://e.com/m.png\n)\n![h](http://e.com/h.png)\n")
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let transport = FakeTransport(["https://e.com/m.png": .response(png, mimeType: "image/png")])
        let result = await session.downloadRemoteImages(inNote: note, transport: transport)
        // the plain http image is not offered at all: the preview cannot show it
        #expect(result == RemoteImageDownloadResult(total: 1, downloaded: 1))
        #expect(
            session.openNote?.editor.text
                == withID("![p](\nattachments/m-2026-12-20-0905.png\n)\n![h](http://e.com/h.png)\n", path: note))
    }

    @Test func aNoteWithoutRemoteImagesFetchesNothing() async throws {
        let (folder, session) = try await open("# Plain\n![a](attachments/a.png)\n")
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let transport = FakeTransport([:])
        let result = await session.downloadRemoteImages(inNote: note, transport: transport)
        #expect(result == RemoteImageDownloadResult(total: 0, downloaded: 0))
        #expect(transport.requests.isEmpty)
    }

    @Test func theCurrentTextOfTheEditorIsWhatIsRewritten() async throws {
        let (folder, session) = try await open("![](https://e.com/a.png)\n")
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let transport = FakeTransport(["https://e.com/a.png": .response(png, mimeType: "image/png")])
        // The links are found again in the text as it is when the files are stored, not in the one the click saw.
        let editor = try #require(session.openNote?.editor)
        _ = editor.applyTextChange(to: "typed\n![](https://e.com/a.png)\n")
        let result = await session.downloadRemoteImages(inNote: note, transport: transport)
        #expect(result == RemoteImageDownloadResult(total: 1, downloaded: 1))
        #expect(session.openNote?.path == note)
        #expect(editor.text == "typed\n![](attachments/a-2026-12-20-0905.png)\n")
    }
}
