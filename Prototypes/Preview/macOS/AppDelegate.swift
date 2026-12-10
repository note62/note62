import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: MainController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = MainController(arguments: CommandLine.arguments)
        controller?.show()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
