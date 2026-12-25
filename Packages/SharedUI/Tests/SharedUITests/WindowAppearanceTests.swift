#if os(macOS)
import AppKit
import Testing

@testable import SharedUI

/// The mode of the settings goes to every window but the one of the status item, which follows the menu bar (#1283).
/// The windows are never shown.
@MainActor
@Suite struct WindowAppearanceTests {
    private func window() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theWindowOfTheStatusItemIsLeftAlone(name: NSAppearance.Name) {
        let status = window()
        let other = window()
        WindowAppearance.set(NSAppearance(named: name), on: [status, other], statusWindow: status)
        #expect(status.appearance == nil)
        #expect(other.appearance?.name == name)
        // Following the system takes the forced appearance back from the others.
        WindowAppearance.set(nil, on: [status, other], statusWindow: status)
        #expect(other.appearance == nil)
    }

    @Test func withoutAStatusItemEveryWindowGetsTheMode() {
        let windows = [window(), window()]
        WindowAppearance.set(NSAppearance(named: .darkAqua), on: windows, statusWindow: nil)
        #expect(windows.map { $0.appearance?.name } == [.darkAqua, .darkAqua])
    }
}
#endif
