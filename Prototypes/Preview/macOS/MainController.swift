import AppKit
import WebKit

/// Plain text editor next to the WKWebView preview. Not the real editor (see Prototypes/Editor),
/// only enough to test live updates, scroll sync and task clicks.
@MainActor
final class MainController: NSObject, NSTextViewDelegate, PreviewControllerDelegate {
    let window: NSWindow
    let preview: PreviewController
    let textView: NSTextView
    let scrollView: NSScrollView
    let notePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var currentNote = "Uvod.md"
    private var lineStarts: [Int] = [0]
    private var syncing = false
    private let args: [String]
    private var tests: PreviewTests?
    private var splitView: NSSplitView?
    private var activity: NSObjectProtocol?

    init(arguments: [String]) {
        args = arguments
        let res = Bundle.main.resourceURL!
        preview = PreviewController(appRoot: res.appendingPathComponent("dist"), vaultRoot: res.appendingPathComponent("SampleVault"))
        preview.schemeHandler.allowRemoteImages = arguments.contains("--remote-images")

        scrollView = NSTextView.scrollableTextView()
        textView = scrollView.documentView as! NSTextView
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 8, height: 8)

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()

        window.title = NSLocalizedString("window.title", comment: "Window title")
        textView.delegate = self
        preview.delegate = self

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(scrollView)
        split.addArrangedSubview(preview.webView)
        scrollView.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        preview.webView.widthAnchor.constraint(greaterThanOrEqualToConstant: 400).isActive = true
        splitView = split

        notePopup.target = self
        notePopup.action = #selector(noteChosen(_:))
        notePopup.addItems(withTitles: preview.index.notes)
        let label = NSTextField(labelWithString: NSLocalizedString("toolbar.openNote", comment: "Label of the note picker"))
        let bar = NSStackView(views: [label, notePopup])
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)

        let root = NSStackView(views: [bar, split])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .leading
        split.translatesAutoresizingMaskIntoConstraints = false
        split.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        window.contentView = root

        NotificationCenter.default.addObserver(self, selector: #selector(editorScrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        scrollView.contentView.postsBoundsChangedNotifications = true
    }

    func show() {
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        splitView?.setPosition(window.contentView!.bounds.width / 2, ofDividerAt: 0)
        if let i = args.firstIndex(of: "--note"), i + 1 < args.count { currentNote = args[i + 1] }
        notePopup.selectItem(withTitle: currentNote)
        setText(preview.index.text(of: currentNote) ?? "")
        preview.load()
        window.makeFirstResponder(textView)

        if args.contains("--selftest") || args.contains("--bench") {
            // without this App Nap throttles timers of a window nobody looks at, which skews the measurements
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "benchmark")
            let t = PreviewTests(preview: preview)
            tests = t
            Task { @MainActor in
                if args.contains("--selftest") { exit(Int32(await t.runSelfTest())) }
                await t.runBenchmark()
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--screenshot"), i + 1 < args.count {
            let out = URL(fileURLWithPath: args[i + 1])
            Task { @MainActor in await self.takeScreenshot(to: out) }
        }
    }

    // MARK: text <-> preview

    private func setText(_ s: String) {
        textView.string = s
        rebuildLineStarts()
        preview.scheduleUpdate(text: s, notePath: currentNote)
    }

    private func rebuildLineStarts() {
        let ns = textView.string as NSString
        var starts = [0]
        var i = 0
        while i < ns.length {
            let r = ns.lineRange(for: NSRange(location: i, length: 0))
            i = NSMaxRange(r)
            if i < ns.length || ns.character(at: ns.length - 1) == 10 { starts.append(i) }
        }
        lineStarts = starts
    }

    func textDidChange(_ notification: Notification) {
        rebuildLineStarts()
        preview.scheduleUpdate(text: textView.string, notePath: currentNote)
    }

    @objc private func noteChosen(_ sender: NSPopUpButton) {
        guard let title = sender.titleOfSelectedItem else { return }
        currentNote = title
        setText(preview.index.text(of: title) ?? "")
        scrollView.contentView.scroll(to: .zero)
    }

    // MARK: scroll sync (editor -> preview)

    private func firstVisibleLine() -> Double {
        let visible = scrollView.contentView.bounds
        let origin = textView.textContainerOrigin
        let p = NSPoint(x: 4, y: visible.minY - origin.y + 2)
        let idx = textView.characterIndexForInsertion(at: NSPoint(x: p.x, y: max(p.y, 0) + origin.y))
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= idx { lo = mid } else { hi = mid - 1 }
        }
        return Double(lo)
    }

    @objc private func editorScrolled() {
        guard preview.isReady else { return }
        preview.scroll(toLine: firstVisibleLine())
    }

    // MARK: PreviewControllerDelegate

    func preview(_ preview: PreviewController, toggleTaskAtLine line: Int) {
        guard let edit = TaskEditing.toggle(in: textView.string, line: line, today: TaskEditing.todayString()) else { return }
        if textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) {
            textView.textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
            textView.didChangeText()
        }
    }

    func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String) {
        guard let path, preview.index.notes.contains(path) else { return }
        currentNote = path
        notePopup.selectItem(withTitle: path)
        setText(preview.index.text(of: path) ?? "")
    }

    func preview(_ preview: PreviewController, openURL url: URL) { NSWorkspace.shared.open(url) }

    func preview(_ preview: PreviewController, editLine line: Int) {
        guard line >= 0, line < lineStarts.count else { return } // the number comes from the page
        let start = lineStarts[line]
        textView.setSelectedRange(NSRange(location: start, length: 0))
        textView.scrollRangeToVisible(NSRange(location: start, length: 0))
        window.makeFirstResponder(textView)
    }

    // MARK: screenshot (renders the window content to PNG)

    @MainActor
    private func takeScreenshot(to url: URL) async {
        await preview.waitUntilReady()
        _ = try? await preview.update(text: textView.string, notePath: currentNote)
        await preview.whenDiagramsIdle()
        try? await Task.sleep(nanoseconds: 800_000_000)
        if let i = args.firstIndex(of: "--scroll-line"), i + 1 < args.count, let n = Double(args[i + 1]) {
            preview.scroll(toLine: n)
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        let size = window.contentView!.bounds.size
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        NSRect(origin: .zero, size: size).fill()
        // editor
        if let rep = scrollView.bitmapImageRepForCachingDisplay(in: scrollView.bounds) {
            scrollView.cacheDisplay(in: scrollView.bounds, to: rep)
            let frame = scrollView.convert(scrollView.bounds, to: window.contentView!)
            rep.draw(in: frame)
        }
        image.unlockFocus()
        let web = await withCheckedContinuation { (c: CheckedContinuation<NSImage?, Never>) in
            preview.webView.takeSnapshot(with: nil) { img, _ in c.resume(returning: img) }
        }
        let final = NSImage(size: size)
        final.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size))
        if let web {
            let frame = preview.webView.convert(preview.webView.bounds, to: window.contentView!)
            web.draw(in: frame)
        }
        final.unlockFocus()
        if let tiff = final.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
            print("screenshot written: \(url.path)")
        }
        exit(0)
    }
}
