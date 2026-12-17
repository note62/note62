import AgentKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VaultKit

@testable import SharedUI

/// An image drawn in the test: a flat colour, or noise that does not compress.
func makeTestImage(width: Int, height: Int, noise: Bool = false, as type: UTType = .png) -> Data {
    var pixels = [UInt8](repeating: 200, count: width * height * 4)
    if noise {
        // A fast generator with a fixed seed: the picture is the same in every run.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for index in pixels.indices {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            pixels[index] = UInt8(truncatingIfNeeded: state >> 24)
        }
    }
    let image = pixels.withUnsafeMutableBytes { buffer -> CGImage? in
        let context = CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        return context?.makeImage()
    }
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image!, nil)
    CGImageDestinationFinalize(destination)
    return output as Data
}

private func pixelSize(_ data: Data) -> (Int, Int)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? Int,
        let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    return (width, height)
}

@Suite struct AgentImageIntakeTests {
    @Test func aSmallPNGGoesAsItIs() throws {
        let data = makeTestImage(width: 40, height: 30)
        let image = try AgentImageIntake.image(from: .data(data, name: "shot"))
        #expect(image.mimeType == "image/png")
        #expect(image.data == data)
        #expect(image.name == "shot")
    }

    @Test func aTIFFFromTheClipboardBecomesAPNG() throws {
        let tiff = makeTestImage(width: 64, height: 48, as: .tiff)
        #expect(AgentImage.mimeType(of: tiff) == nil)
        let image = try AgentImageIntake.image(from: .data(tiff, name: nil))
        #expect(image.mimeType == "image/png")
        #expect(AgentImage.mimeType(of: image.data) == "image/png")
        #expect(pixelSize(image.data)! == (64, 48))
    }

    @Test func anImageOverTheLimitIsScaledDown() throws {
        let data = makeTestImage(width: 2_400, height: 1_800, noise: true)
        #expect(data.count > AgentImage.maxBytes)
        let image = try AgentImageIntake.image(from: .data(data, name: "big"))
        #expect(image.data.count <= AgentImage.maxBytes)
        #expect(AgentImage.supportedMimeTypes.contains(image.mimeType))
        let size = try #require(pixelSize(image.data))
        #expect(max(size.0, size.1) < 2_400)
    }

    @Test func whatIsNotAnImageIsRefused() {
        #expect(throws: AgentImageRejection.notAnImage) {
            try AgentImageIntake.image(from: .data(Data("hello".utf8), name: "x"))
        }
        #expect(throws: AgentImageRejection.notAnImage) { try AgentImageIntake.image(from: .data(Data(), name: "x")) }
    }

    @Test func onlyWhatTheSystemDecodesCountsAsAnImageFile() {
        for name in ["a.png", "a.jpg", "a.gif", "a.tiff"] {
            #expect(AgentImageIntake.isImageFile(URL(fileURLWithPath: "/tmp/\(name)")), "\(name)")
        }
        for name in ["a.svg", "a.txt", "a.pdf", "a"] {
            #expect(!AgentImageIntake.isImageFile(URL(fileURLWithPath: "/tmp/\(name)")), "\(name)")
        }
    }

    @Test func aHugeInputIsRefusedWithoutDecoding() {
        let data = Data(count: AgentImageIntake.maxInputBytes + 1)
        #expect(throws: AgentImageRejection.tooLarge) { try AgentImageIntake.image(from: .data(data, name: "x")) }
    }

    @Test func aCopiedImageFileIsRead() throws {
        let folder = try TempFolder()
        let data = makeTestImage(width: 20, height: 20)
        try folder.writeBytes("Pictures/cat.png", [UInt8](data))
        let image = try AgentImageIntake.image(from: .file(folder.url.appendingPathComponent("Pictures/cat.png")))
        #expect(image.name == "cat.png")
        #expect(image.data == data)
    }

    @Test func aFileThatIsNotAnImageIsNotRead() throws {
        let folder = try TempFolder()
        try folder.write("note.txt", "text\n")
        #expect(throws: AgentImageRejection.notAnImage) {
            try AgentImageIntake.image(from: .file(folder.url.appendingPathComponent("note.txt")))
        }
        // A picture by its name only.
        try folder.write("fake.png", "not a picture\n")
        #expect(throws: AgentImageRejection.notAnImage) {
            try AgentImageIntake.image(from: .file(folder.url.appendingPathComponent("fake.png")))
        }
    }

    @Test func aLockedFileIsNeverReadOrSent() throws {
        let folder = try TempFolder()
        try folder.writeBytes("cat.png.n62lock", [UInt8](makeTestImage(width: 8, height: 8)))
        #expect(throws: AgentImageRejection.locked) {
            try AgentImageIntake.image(from: .file(folder.url.appendingPathComponent("cat.png.n62lock")))
        }
    }

    @Test func anImageInsideTheVaultMustBeOneTheAgentMaySee() throws {
        let folder = try TempFolder()
        let bytes = [UInt8](makeTestImage(width: 8, height: 8))
        try folder.writeBytes("Photos/open.png", bytes)
        try folder.writeBytes("Private/hidden.png", bytes)
        try folder.writeBytes("Photos/twin.png", bytes)
        try folder.write("Photos/twin.png.n62lock", "N62LOCK 1\n")
        let access = AgentNoteAccess(vault: try Vault.open(at: folder.url), excludedFolders: ["Private"])
        _ = try AgentImageIntake.image(
            from: .file(folder.url.appendingPathComponent("Photos/open.png")), access: access)
        for path in ["Private/hidden.png", "Photos/twin.png"] {
            #expect(throws: AgentImageRejection.locked) {
                try AgentImageIntake.image(from: .file(folder.url.appendingPathComponent(path)), access: access)
            }
        }
    }
}
