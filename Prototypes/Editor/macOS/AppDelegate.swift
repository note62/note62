import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var controller: EditorController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        let args = Array(CommandLine.arguments.dropFirst())
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        controller = EditorController()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = String(localized: "window.title")
        window.contentView = controller.scrollView
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(controller.textView)
        controller.window = window
        print("window-number: \(window.windowNumber)")

        let path = value("--file")
        let text: String
        if let path, let s = try? String(contentsOfFile: path, encoding: .utf8) {
            text = s
        } else if let url = Bundle.main.url(forResource: "demo", withExtension: "md"), let s = try? String(contentsOf: url, encoding: .utf8) {
            text = s
        } else {
            text = "# Prázdný prototyp\n"
        }

        if let out = value("--bench-out") {
            // Timer, not GCD: the benchmark spins the run loop and GCD does not re-enter the main queue.
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
                Bench.run(host: self.controller, text: text, label: "macOS, \(ProcessInfo.processInfo.operatingSystemVersionString)") { report in
                    try? report.write(toFile: out, atomically: true, encoding: .utf8)
                    print(report)
                    NSApp.terminate(nil)
                }
            }
            return
        }
        controller.engine.load(text)
        if args.contains("--selftest") {
            Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { _ in SelfTest.run(self.controller) }
        }
        if let snap = value("--snapshot") {
            Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { _ in
                self.controller.snapshot(to: snap)
                NSApp.terminate(nil)
            }
        }
        if args.contains("--demo-popover") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.controller.demoChipPopover() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: String(localized: "menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: String(localized: "menu.edit"))
        edit.addItem(withTitle: String(localized: "menu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: String(localized: "menu.redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "menu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "menu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "menu.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }
}
