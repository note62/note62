#if os(macOS)
import AppKit
import Testing

@testable import SharedUI

/// The chosen icon on the app bundle itself (#1238): Stage Manager and Finder show the icon of the bundle. A
/// throwaway folder stands in for the app.
@MainActor
struct BundleIconKeeperTests {
    /// A folder as the bundle and a writer that only creates and removes the icon file, counting the calls.
    private final class App {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).app")
        let defaults = TestDefaults()
        var writes: [Bool] = []
        var writable = true

        init() throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        var iconFile: String { url.path + "/Icon\r" }
        var hasIcon: Bool { FileManager.default.fileExists(atPath: iconFile) }

        @MainActor var keeper: BundleIconKeeper {
            BundleIconKeeper(
                bundlePath: url.path, defaults: defaults.defaults,
                image: { _ in NSImage(size: NSSize(width: 16, height: 16)) },
                setIcon: { [unowned self] image, _ in
                    guard writable else { return false }
                    writes.append(image != nil)
                    if image == nil {
                        try? FileManager.default.removeItem(atPath: iconFile)
                    } else {
                        FileManager.default.createFile(atPath: iconFile, contents: nil)
                    }
                    return true
                })
        }
    }

    @Test func chosenIconIsOnTheBundle() throws {
        let bundle = try App()
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let keeper = BundleIconKeeper(bundlePath: bundle.url.path, defaults: bundle.defaults.defaults) { _ in image }

        keeper.apply("DockIconRoseHeart")
        #expect(bundle.hasIcon)

        keeper.apply(nil)
        #expect(!bundle.hasIcon)
    }

    @Test func writesOnlyAChange() throws {
        let bundle = try App()
        bundle.keeper.apply("A")
        bundle.keeper.apply("A")
        #expect(bundle.writes == [true])
        bundle.keeper.apply("B")
        #expect(bundle.writes == [true, true])
    }

    /// An update replaces the whole bundle, and the icon with it.
    @Test func writesAgainAfterAnUpdate() throws {
        let bundle = try App()
        bundle.keeper.apply("A")
        try FileManager.default.removeItem(atPath: bundle.iconFile)
        bundle.keeper.apply("A")
        #expect(bundle.hasIcon)
        #expect(bundle.writes == [true, true])
    }

    @Test func defaultStyleRemovesTheIconOnce() throws {
        let bundle = try App()
        bundle.keeper.apply("A")
        bundle.keeper.apply(nil)
        bundle.keeper.apply(nil)
        #expect(!bundle.hasIcon)
        #expect(bundle.writes == [true, false])
    }

    /// Without a chosen icon nothing changes, also not an icon the person pasted in Finder.
    @Test func defaultStyleLeavesAnIconOfThePerson() throws {
        let bundle = try App()
        FileManager.default.createFile(atPath: bundle.iconFile, contents: nil)
        bundle.keeper.apply(nil)
        #expect(bundle.hasIcon)
        #expect(bundle.writes.isEmpty)
    }

    @Test func aBundleThatCannotBeWrittenIsTriedAgain() throws {
        let bundle = try App()
        bundle.writable = false
        bundle.keeper.apply("A")
        #expect(bundle.defaults.defaults.string(forKey: BundleIconKeeper.appliedKey) == nil)
        bundle.writable = true
        bundle.keeper.apply("A")
        #expect(bundle.hasIcon)
    }
}
#endif
