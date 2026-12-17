#if DEBUG
import AppKit
import WebKit

/// Debug builds only: `-N62Screenshot <prefix>` writes PNGs of the app window (`<prefix>-1.png` after 4 s,
/// `<prefix>-2.png` after 9 s) and quits. It draws the window itself, so it also works when the screen is
/// locked or no one is logged in to the display (CI, screenshots for pull requests). The rows of the sidebar
/// table are drawn one by one, because `cacheDisplay` of the whole window leaves them out.
@MainActor
enum DebugScreenshot {
    /// `-N62DebugType <text>` types `text` at the end of the note in the editor after 2.5 s (through the text
    /// view, like the keyboard would), `-N62DebugClick <css selector>` clicks that element of the preview
    /// after 3 s. Both run before the screenshots, so that these show the result.
    private static func scheduleAutomation() {
        let defaults = UserDefaults.standard
        if let text = defaults.string(forKey: "N62DebugType") {
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 300 }),
                    let textView = textViews(in: window.contentView?.superview ?? NSView()).max(by: {
                        $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
                    })
                else { return }
                // the keys of `osascript` (a test of the keyboard) go to the editor
                window.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
                textView.insertText(text, replacementRange: textView.selectedRange())
            }
        }
        // `-N62DebugScrollEditor <points>` scrolls the editor, `-N62DebugScrollPreview <points>` the preview, like the
        // user would (so side by side the other half follows), after 5.5 s: between the two screenshots.
        for (key, isEditor) in [("N62DebugScrollEditor", true), ("N62DebugScrollPreview", false)] {
            guard let points = defaults.string(forKey: key).flatMap(Double.init) else { continue }
            Task {
                try? await Task.sleep(for: .seconds(5.5))
                guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 300 }),
                    let root = window.contentView?.superview
                else { return }
                if isEditor {
                    let view = textViews(in: root).max(by: {
                        $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
                    })
                    guard let clip = view?.enclosingScrollView?.contentView else { return }
                    clip.scroll(to: NSPoint(x: 0, y: points))
                    view?.enclosingScrollView?.reflectScrolledClipView(clip)
                } else if let web = webViews(in: root).first {
                    _ = try? await web.evaluateJavaScript("document.scrollingElement.scrollTop = \(points)")
                }
            }
        }
        if let selector = defaults.string(forKey: "N62DebugClick") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 300 }),
                    let web = webViews(in: window.contentView?.superview ?? NSView()).first
                else { return }
                let script = "document.querySelector(\(selector.debugDescription))?.click()"
                _ = try? await web.evaluateJavaScript(script)
            }
        }
    }

    private static func textViews(in view: NSView) -> [NSTextView] {
        (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
    }

    static func scheduleIfRequested() {
        scheduleAutomation()
        if wantsSettings {
            Task {
                try? await Task.sleep(for: .seconds(2))
                // The menu item of the app menu (⌘,) opens the window the same way a click does.
                let items = NSApp.mainMenu?.items.first?.submenu?.items ?? []
                if let item = items.first(where: { $0.keyEquivalent == "," }), let action = item.action {
                    NSApp.sendAction(action, to: item.target, from: item)
                }
            }
        }
        guard let prefix = UserDefaults.standard.string(forKey: "N62Screenshot") else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            await capture(to: "\(prefix)-1.png")
            captureSettingsWindow(to: "\(prefix)-settings.png")
            capturePopover(to: "\(prefix)-popover.png")
            // `-N62ScreenshotDelay <seconds>` waits longer for the second picture (an agent that answers slowly).
            let extra = UserDefaults.standard.double(forKey: "N62ScreenshotDelay")
            try? await Task.sleep(for: .seconds(5 + extra))
            await capture(to: "\(prefix)-2.png")
            if DebugSync.conflicts {
                // The conflict window opens after the conflicts were made (see `DebugSync`).
                try? await Task.sleep(for: .seconds(18))
                captureWindow(identifierContaining: "conflicts", to: "\(prefix)-conflicts.png")
            }
            NSApp.terminate(nil)
        }
    }

    private static func tables(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { tables(in: $0) }
    }

    /// Draws `view` over an opaque `background` (transparent views would otherwise come out black).
    private static func snapshot(_ view: NSView, background: NSColor) -> NSImage? {
        let scale = 2
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale,
                pixelsHigh: Int(view.bounds.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        rep.size = view.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        background.setFill()
        NSRect(origin: .zero, size: view.bounds.size).fill()
        view.displayIgnoringOpacity(view.bounds, in: context)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    private static func webViews(in view: NSView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap { webViews(in: $0) }
    }

    /// The window is drawn offscreen, where the scroll pockets of the title bar (the system's edge effect under the
    /// top bar) come out as a white wash over the tab bar; they are left out of the picture.
    private static func hidePockets(in view: NSView) {
        if String(describing: type(of: view)).contains("Pocket") { view.isHidden = true }
        for sub in view.subviews { hidePockets(in: sub) }
    }

    /// `-N62OpenSettings YES` opens the Settings window (with `-N62SettingsTab`) and the screenshots show it.
    private static var wantsSettings: Bool { UserDefaults.standard.bool(forKey: "N62OpenSettings") }

    private static var targetWindow: NSWindow? {
        let settings = NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true }
        if wantsSettings, let settings {
            // The pane scrolls; the picture shows all of it.
            if settings.frame.height < 800 {
                settings.setContentSize(NSSize(width: SettingsView.defaultWidth, height: 820))
            }
            return settings
        }
        return NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 300 })
    }

    private static func capture(to path: String) async {
        let listing = NSApp.windows.map { "\($0.identifier?.rawValue ?? "-") | \($0.title) | \($0.frame.size)" }
        try? listing.joined(separator: "\n").write(toFile: path + ".windows.txt", atomically: true, encoding: .utf8)
        guard let window = targetWindow,
            let frameView = window.contentView?.superview
        else { return }
        hidePockets(in: frameView)
        guard let base = snapshot(frameView, background: .windowBackgroundColor) else { return }
        // A web view is not drawn by `displayIgnoringOpacity`: its own snapshot is put over the window.
        var snapshots: [(NSImage, NSRect)] = []
        for web in webViews(in: frameView) where !web.isHidden && web.bounds.width > 10 {
            if let image = try? await web.takeSnapshot(configuration: WKSnapshotConfiguration()) {
                snapshots.append((image, frameView.convert(web.bounds, from: web)))
            }
        }
        // Composed in a bitmap of its own: `lockFocus` of an image needs a display, which a locked screen lacks.
        let scale = 2
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(frameView.bounds.width) * scale,
                pixelsHigh: Int(frameView.bounds.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return }
        rep.size = frameView.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        base.draw(in: frameView.bounds)
        for table in tables(in: frameView) {
            let visible = table.rows(in: table.visibleRect)
            // A list without rows (an empty panel) has nothing to draw: asking for row -1 would raise.
            guard visible.length > 0 else { continue }
            let lastRow = table.rowView(atRow: visible.location + visible.length - 1, makeIfNecessary: true)
            if let last = lastRow {
                // Below the last row the sidebar column would stay black.
                let lastFrame = frameView.convert(last.bounds, from: last)
                NSColor(white: 0.95, alpha: 1).setFill()
                NSRect(x: lastFrame.minX, y: 0, width: lastFrame.width, height: lastFrame.minY).fill()
            }
            for row in visible.location..<(visible.location + visible.length) {
                guard let rowView = table.rowView(atRow: row, makeIfNecessary: true) else { continue }
                // The selection highlight comes out black offscreen: draw it by hand instead.
                let selected = rowView.isSelected
                rowView.isSelected = false
                let gray = NSColor(white: 0.95, alpha: 1)
                let background = selected ? (gray.blended(withFraction: 0.25, of: .controlAccentColor) ?? gray) : gray
                let image = snapshot(rowView, background: background)
                rowView.isSelected = selected
                image?.draw(in: frameView.convert(rowView.bounds, from: rowView))
            }
        }
        for (image, frame) in snapshots { image.draw(in: frame) }
        // A sheet is a window of its own: it is drawn over the top of the window, where the system puts it.
        let sheetView = window.attachedSheet?.contentView?.superview
        if let sheetView, let image = snapshot(sheetView, background: .windowBackgroundColor) {
            let size = sheetView.bounds.size
            let origin = NSPoint(x: (frameView.bounds.width - size.width) / 2, y: frameView.bounds.height - size.height)
            image.draw(in: NSRect(origin: origin, size: size))
        }
        // A popover is a window of its own, too: it is drawn where the system put it relative to the window.
        for popover in NSApp.windows
        where popover.isVisible && String(describing: type(of: popover)).contains("Popover") {
            guard let view = popover.contentView,
                let image = snapshot(view, background: .windowBackgroundColor)
            else { continue }
            let inWindow = view.convert(view.bounds, to: nil)
            let origin = NSPoint(
                x: popover.frame.minX + inWindow.minX - window.frame.minX,
                y: popover.frame.minY + inWindow.minY - window.frame.minY)
            let clip = NSBezierPath(
                roundedRect: NSRect(origin: origin, size: view.bounds.size), xRadius: 10, yRadius: 10)
            NSGraphicsContext.saveGraphicsState()
            clip.addClip()
            image.draw(in: NSRect(origin: origin, size: view.bounds.size))
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// A window of a scene with this identifier (when it is open) in a file of its own.
    private static func captureWindow(identifierContaining part: String, to path: String) {
        guard
            let window = NSApp.windows.first(where: {
                $0.isVisible && ($0.identifier?.rawValue.contains(part) ?? false)
            }),
            let view = window.contentView?.superview, let image = snapshot(view, background: .windowBackgroundColor),
            let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff)
        else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// The window of an open popover (`-N62OpenModelPopover YES` opens the one of the model and the effort).
    private static func capturePopover(to path: String) {
        let popover = NSApp.windows.first {
            $0.isVisible && $0.contentView != nil && String(describing: type(of: $0)).contains("Popover")
        }
        guard let window = popover, let view = window.contentView?.superview,
            let image = snapshot(view, background: .windowBackgroundColor),
            let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff)
        else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// The Settings window (when it is open) in a file of its own.
    private static func captureSettingsWindow(to path: String) {
        let other = NSApp.windows.first {
            $0.isVisible && $0.contentView != nil && $0.frame.width > 400 && $0.frame.width < 700
                && !String(describing: type(of: $0)).contains("Popover")
        }
        guard let window = other, let view = window.contentView?.superview,
            let image = snapshot(view, background: .windowBackgroundColor),
            let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff)
        else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
