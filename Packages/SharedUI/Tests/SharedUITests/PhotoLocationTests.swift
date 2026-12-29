import CoreGraphics
import Foundation
import ImageIO
import Observation
import Testing
import UniformTypeIdentifiers
import VaultKit

@testable import SharedUI

/// A photo put into the vault loses the place where it was taken, and nothing else (#1496). The photos are drawn here
/// and their coordinates and place names are made up.
@MainActor @Suite struct PhotoLocationTests {
    @Test(arguments: [UTType.jpeg, .heic, .png])
    func aStoredPhotoHasNoLocation(type: UTType) async throws {
        let folder = try TempFolder()
        try folder.write("Trip.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let photo = try SyntheticPhoto.data(type)
        #expect(SyntheticPhoto.places(in: photo).isEmpty == false)

        let stored = session.storeAttachments(
            [.image(photo, fileExtension: type.preferredFilenameExtension ?? "")], forNote: "Trip.md")

        let written = try Data(contentsOf: folder.url.appendingPathComponent(#require(stored.first)))
        #expect(SyntheticPhoto.places(in: written) == [])
        #expect(session.attachmentFailure == nil)
        // Nothing else is lost.
        #expect(try SyntheticPhoto.pixels(written) == SyntheticPhoto.pixels(photo))
        let before = SyntheticPhoto.properties(photo)
        let after = SyntheticPhoto.properties(written)
        for key in [kCGImagePropertyOrientation, kCGImagePropertyProfileName] {
            #expect(after[key] as? NSObject == before[key] as? NSObject)
        }
        let exif = after[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:05:04 03:02:01")
        #expect(exif?[kCGImagePropertyExifLensModel] as? String == "Lens")
        let iptc = after[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        #expect(iptc?[kCGImagePropertyIPTCObjectName] as? String == "Title")
    }

    @Test(arguments: [UTType.jpeg, .heic, .png, .tiff, .gif])
    func aPhotoWithoutALocationKeepsItsBytes(type: UTType) throws {
        let photo = try SyntheticPhoto.data(type, located: false)
        #expect(try PhotoLocation.removed(from: photo) == photo)
    }

    @Test func whatIsNoPictureKeepsItsBytes() throws {
        for data in [Data(), Data("text".utf8), Data([0xFF, 0xD8, 0xFF]), Data("%PDF-1.4".utf8)] {
            #expect(try PhotoLocation.removed(from: data) == data)
        }
    }

    @Test func aPhotoDroppedIntoTheTreeLosesItsLocationAndTheOriginalKeepsIt() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let original = folder.url.deletingLastPathComponent().appendingPathComponent("photo-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: original) }
        let photo = try SyntheticPhoto.data(.jpeg)
        try photo.write(to: original)

        let stored = try #require(session.importFiles([original], intoFolder: "").first)

        #expect(SyntheticPhoto.places(in: try fileBytes(folder, stored)) == [])
        #expect(try Data(contentsOf: original) == photo)
    }

    @Test func withTheSwitchOffThePhotoStaysAsItIsAlsoAfterARestart() async throws {
        let (folder, session) = try await start()
        #expect(session.removesPhotoLocation)
        session.removesPhotoLocation = false
        session.stop()
        let next = VaultSession(
            vault: session.vault, watcherBackend: .polling(interval: 0.1), preferences: session.preferences)
        await next.start()
        defer { next.stop() }
        #expect(!next.removesPhotoLocation)
        let photo = try SyntheticPhoto.data(.jpeg)

        let stored = next.storeAttachments([.image(photo, fileExtension: "jpg")], forNote: "Trip.md")

        #expect(try fileBytes(folder, #require(stored.first)) == photo)
    }

    @Test func aPhotoOfAProtectedNoteIsEncryptedWithoutItsLocation() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try folder.write("Private/Outside.md", "# Outside\n")

        let stored = session.storeAttachments(
            [.image(try SyntheticPhoto.data(.heic), fileExtension: "heic")], forNote: "Private/Outside.md")

        let path = try #require(stored.first)
        #expect(!folder.exists(path))
        try await session.locks.unlock(password: "pw")
        let plain = try #require(session.locks.sessionHolder.current).decrypt(fileBytes(folder, path + ".n62lock"))
        #expect(SyntheticPhoto.places(in: plain) == [])
        #expect(try SyntheticPhoto.pixels(plain) == SyntheticPhoto.pixels(SyntheticPhoto.data(.heic)))
    }

    /// A format the system cannot rewrite without compressing the picture again.
    @Test func aPhotoThatCannotLoseItsLocationIsRefusedAndTheOthersGoOn() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let gif = try SyntheticPhoto.data(.gif)
        #expect(PhotoLocation.hasLocation(gif))

        let stored = session.storeAttachments(
            [
                .named(gif, base: "Old", fileExtension: "gif"),
                .named(try SyntheticPhoto.data(.jpeg), base: "New", fileExtension: "jpg"),
            ], forNote: "Trip.md")

        #expect(stored.count == 1 && stored[0].contains("New-"))
        #expect(session.attachmentFailure?.name == "Old")
        #expect(session.attachmentFailure?.isPhotoLocation == true)
        #expect(filesContaining(SyntheticPhoto.city, below: folder.url).isEmpty)
    }

    // MARK: - Shared photos

    @Test func aSharedPhotoStoredByAnInterruptedRunIsNotStoredTwice() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let box = mailbox()
        let source = try share(try SyntheticPhoto.data(.jpeg), name: "a.jpg", in: box)
        // The app ended after the photo was stored, before the note.
        _ = session.storeAttachments([.file(source)], forNote: "Inbox/a.md")

        #expect(await ShareClipIntake(mailbox: box, writer: { session }).drain().written == ["Inbox/a.md"])

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path + "/Inbox/attachments")
        #expect(names.count == 1)
    }

    @Test func aPhotoTurnedAnotherWayIsNotTheStoredOne() throws {
        let photo = try SyntheticPhoto.data(.jpeg)
        let stored = try PhotoLocation.removed(from: photo)
        #expect(PhotoLocation.isStoredCopy(stored, of: photo))
        #expect(!PhotoLocation.isStoredCopy(stored, of: try SyntheticPhoto.data(.jpeg, orientation: 3)))
    }

    @Test func aPhotoWithAnotherVideoBehindItIsNotTheStoredOne() throws {
        let still = try SyntheticPhoto.data(.jpeg)
        let first = still + Data("first video".utf8)
        let stored = try PhotoLocation.removed(from: first)
        #expect(PhotoLocation.isStoredCopy(stored, of: first))
        #expect(!PhotoLocation.isStoredCopy(stored, of: still + Data("other video".utf8)))
    }

    /// Only the first picture of a file is compared, so one with more of them is never taken for a stored one.
    @Test func anAnimationWithOtherLaterFramesIsNotTheStoredOne() throws {
        let first = try animation(second: 0.2)
        let other = try animation(second: 0.8)
        let stored = try PhotoLocation.removed(from: first)
        #expect(stored != first)
        #expect(!PhotoLocation.isStoredCopy(stored, of: other))
    }

    @Test func theSwitchIsSeenByTheOtherWindowsOfTheVault() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let other = VaultSession(
            vault: session.vault, watcherBackend: .polling(interval: 0.1), preferences: session.preferences)
        await other.start()
        defer { other.stop() }
        let redrawn = Flag()
        withObservationTracking {
            _ = other.removesPhotoLocation
        } onChange: {
            redrawn.set()
        }

        session.removesPhotoLocation = false

        #expect(redrawn.isSet)
        #expect(!other.removesPhotoLocation)
        withExtendedLifetime(folder) {}
    }

    @Test func aSharedPhotoThatIsRefusedWaitsAndIsSaidOnce() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let box = mailbox()
        _ = try share(try SyntheticPhoto.data(.gif), name: "a.gif", in: box)
        let intake = ShareClipIntake(mailbox: box, writer: { session })

        #expect(await intake.drain() == .init(written: [], rejected: 0, kept: 1))
        #expect(session.attachmentFailure?.isPhotoLocation == true)
        #expect(filesContaining(SyntheticPhoto.city, below: folder.url).isEmpty)
        session.attachmentFailure = nil
        #expect(await intake.drain().kept == 1)
        #expect(session.attachmentFailure == nil)
        session.removesPhotoLocation = false
        let last = await intake.drain()
        #expect(last == .init(written: ["Inbox/a.md"], rejected: 0, kept: 0))
    }

    // MARK: - Unusual files

    @Test(arguments: ["tEXt", "iTXt", "zTXt"])
    func aProfileWithAPlaceInATextOfAPNGIsRefused(type: String) throws {
        // City, as older tools write IPTC: hexadecimal text.
        let profile = Array("\niptc\n      10\n1c025a00054e6f776865\n".utf8)
        let deflated = [UInt8](try (Data(profile) as NSData).compressed(using: .zlib) as Data)
        let keyword = Array("Raw profile type iptc".utf8) + [0]
        let content: [UInt8] =
            switch type {
            case "tEXt": keyword + profile
            case "zTXt": keyword + [0, 0x78, 0x9C] + deflated
            default: keyword + [1, 0, 0, 0, 0x78, 0x9C] + deflated + [1, 2, 3, 4]  // the checksum
            }
        let photo = try png(adding: PNGLocation.chunk(type, content))
        #expect(throws: PhotoLocation.CannotRemove.self) { try PhotoLocation.removed(from: photo) }
    }

    /// A few kilobytes of compressed text can be hundreds of megabytes: it is not unpacked past the limit.
    @Test func aCompressedTextOverTheLimitIsRefused() throws {
        let text = Data(repeating: 0x20, count: PNGLocation.longestText + 1)
        let deflated = [UInt8](try (text as NSData).compressed(using: .zlib) as Data)
        let photo = try png(
            adding: PNGLocation.chunk("zTXt", Array("Raw profile type xmp".utf8) + [0, 0, 0x78, 0x9C] + deflated))
        #expect(photo.count < 100_000)
        #expect(throws: PhotoLocation.CannotRemove.self) { try PhotoLocation.removed(from: photo) }
    }

    @Test func aSinglePropertyInATextOfAPNGGoesAndTheOtherChunksStay() throws {
        let other = PNGLocation.chunk("tEXt", Array("Comment".utf8) + [0] + Array("Sea".utf8))
        let place = PNGLocation.chunk("tEXt", Array("exif:GPSLatitude".utf8) + [0] + Array("12/1".utf8))
        #expect(try PhotoLocation.removed(from: png(adding: other + place)) == png(adding: other))
    }

    @Test(arguments: [ByteOrder.big, .little])
    func theCoordinatesOfAnExifBlockAreOverwritten(order: ByteOrder) throws {
        let short = { (value: Int) in order == .big ? Array(order.bytes(value)[2...]) : Array(order.bytes(value)[..<2])
        }
        let entry = { (tag: Int, type: Int, count: Int, value: Int) in
            short(tag) + short(type) + order.bytes(count) + order.bytes(value)
        }
        // The first directory at 8 (42 bytes), the coordinates at 50 (18 bytes), their value at 68.
        var block: [UInt8] = (order == .big ? [0x4D, 0x4D] : [0x49, 0x49]) + short(42) + order.bytes(8)
        block += short(3) + entry(0x0112, 4, 1, 6) + entry(0x8825, 4, 1, 50) + entry(0x9999, 4, 1, 7) + order.bytes(0)
        block += short(1) + entry(2, 5, 3, 68) + order.bytes(0) + [UInt8](repeating: 9, count: 24)

        #expect(try ExifBlock.removeGPS(from: &block))

        #expect(Array(block[8..<34]) == short(2) + entry(0x0112, 4, 1, 6) + entry(0x9999, 4, 1, 7))
        #expect(!block[50...].contains { $0 != 0 })
        #expect(try !ExifBlock.removeGPS(from: &block))
        // Cut in the middle of the coordinates: refused, no crash.
        var damaged: [UInt8] = (order == .big ? [0x4D, 0x4D] : [0x49, 0x49]) + short(42) + order.bytes(8)
        damaged += short(1) + entry(0x8825, 4, 1, 4000) + order.bytes(0)
        #expect(throws: PhotoLocation.CannotRemove.self) { try ExifBlock.removeGPS(from: &damaged) }
    }

    @Test(arguments: [false, true])
    func theVideoBehindAPhotoLosesOnlyItsLocation(located: Bool) throws {
        let place = Array("+12.5000+045.2500/".utf8)
        let atom: [UInt8] = [0, 0, 0, 30, 0xA9, 0x78, 0x79, 0x7A, 0, 18, 0x15, 0xC7] + place
        let photo = try SyntheticPhoto.data(.jpeg, located: located) + Data(atom) + Data("rest".utf8)
        #expect(PhotoLocation.hasLocation(photo))

        let cleaned = try PhotoLocation.removed(from: photo)

        #expect(SyntheticPhoto.places(in: cleaned) == [])
        // The atom is free space of the same length.
        let free = Data([0, 0, 0, 30]) + Data("free".utf8) + Data(count: 22)
        #expect(cleaned.suffix(34) == free + Data("rest".utf8))
        #expect(try SyntheticPhoto.pixels(cleaned) == SyntheticPhoto.pixels(photo))
    }

    // MARK: - Helpers

    private func start() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write("Trip.md")
        let defaults = TestDefaults()
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
            preferences: defaults.defaults)
        await session.start()
        return (folder, session)
    }

    private func mailbox() -> ShareClipMailbox {
        ShareClipMailbox(
            directory: FileManager.default.temporaryDirectory.appending(path: "n62-share-" + UUID().uuidString))
    }

    private func share(_ photo: Data, name: String, in box: ShareClipMailbox) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "n62-source-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try photo.write(to: url)
        var staging = box.staging()
        try staging.add(url, photo: false)
        _ = try box.submit(ShareClip(captured: Date()), staging: staging)
        return url
    }

    /// An animated PNG of two frames with coordinates; `second` is the gray of the second one.
    private func animation(second: CGFloat) throws -> Data {
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 2, nil))
        for gray in [0.5, second] {
            let context = try #require(
                CGContext(
                    data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            let properties: [CFString: Any] = [
                kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.1],
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                ],
            ]
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// A PNG without a location, with `chunks` before its end.
    private func png(adding chunks: [UInt8]) throws -> Data {
        let photo = try SyntheticPhoto.data(.png, located: false)
        return photo.dropLast(12) + Data(chunks) + photo.suffix(12)
    }
}

/// Photos drawn by the test.
enum SyntheticPhoto {
    static let city = "Nowhereville"

    /// A small picture in Display P3, taken on 4 May 2026, turned on its side, with coordinates and place names.
    static func data(_ type: UTType, located: Bool = true, orientation: Int = 6) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(
            CGContext(
                data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in 0..<64 {
            context.setFillColor(CGColor(red: Double(x) / 64, green: 0.4, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 1, height: 48))
        }
        var properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:05:04 03:02:01", kCGImagePropertyExifLensModel: "Lens",
            ],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCObjectName: "Title"],
        ]
        if located {
            properties[kCGImagePropertyGPSDictionary] =
                [
                    kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                    kCGImagePropertyGPSLongitude: 45.25, kCGImagePropertyGPSLongitudeRef: "E",
                ] as [CFString: Any]
            properties[kCGImagePropertyIPTCDictionary] = [
                kCGImagePropertyIPTCObjectName: "Title", kCGImagePropertyIPTCCity: city,
                kCGImagePropertyIPTCSubLocation: city, kCGImagePropertyIPTCCountryPrimaryLocationName: city,
            ]
        }
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func properties(_ data: Data) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [:] }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    /// What of the place is still in the file, also as bytes no reader shows.
    static func places(in data: Data) -> [String] {
        let properties = properties(data)
        var found: [String] = []
        if properties[kCGImagePropertyGPSDictionary] != nil { found.append("GPS") }
        let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        for key in [
            kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCCountryPrimaryLocationName,
        ] where iptc[key] != nil { found.append(key as String) }
        if data.range(of: Data(city.utf8)) != nil { found.append("bytes") }
        return found
    }

    static func pixels(_ data: Data) throws -> Data {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try #require(image.dataProvider?.data) as Data
    }
}
