import AppKit

final class EditorTextView: NSTextView {
    /// Return true when the click was consumed (task circle, chip).
    var clickHandler: ((Int, NSPoint) -> Bool)?
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if clickHandler?(characterIndexForInsertion(at: p), p) == true { return }
        super.mouseDown(with: event)
    }
}

final class EditorController: NSObject, NSTextViewDelegate, NSPopoverDelegate, BenchHost {
    let scrollView = NSScrollView()
    let textView: EditorTextView
    let chrome = EditorChrome()
    let factory: FragmentFactory
    let engine: HighlightEngine
    weak var window: NSWindow?
    var popover: NSPopover?
    var session: DatePickSession?
    private var pendingAt: Int?
    private var lastCaretLine: NSRange?

    override init() {
        textView = EditorTextView(usingTextLayoutManager: true)
        factory = FragmentFactory(chrome: chrome)
        engine = HighlightEngine(storage: textView.textStorage!)
        super.init()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.documentView = textView
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 24, height: 16)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = Theme.font()
        textView.delegate = self
        textView.clickHandler = { [weak self] idx, p in self?.handleClick(index: idx, point: p) ?? false }
        textView.textLayoutManager?.delegate = factory
    }

    // MARK: Helpers

    var tlm: NSTextLayoutManager { textView.textLayoutManager! }

    func textRange(_ r: NSRange) -> NSTextRange? {
        let cm = tlm.textContentManager!
        guard let s = cm.location(cm.documentRange.location, offsetBy: r.location),
              let e = cm.location(s, offsetBy: r.length) else { return nil }
        return NSTextRange(location: s, end: e)
    }

    /// Frame of a character range in text view coordinates (first segment).
    func frame(of r: NSRange) -> NSRect? {
        guard let tr = textRange(r) else { return nil }
        var result: NSRect?
        tlm.enumerateTextSegments(in: tr, type: .standard, options: []) { _, rect, _, _ in
            result = rect
            return false
        }
        guard let r = result else { return nil }
        let o = textView.textContainerOrigin
        return r.offsetBy(dx: o.x, dy: o.y)
    }

    func apply(_ edit: TextEdit) {
        guard textView.shouldChangeText(in: edit.range, replacementString: edit.text) else { return }
        textView.textStorage?.replaceCharacters(in: edit.range, with: edit.text)
        textView.didChangeText()
        if edit.caret >= 0 { textView.setSelectedRange(NSRange(location: edit.caret, length: 0)) }
    }

    // MARK: Delegate

    func textViewDidChangeSelection(_ notification: Notification) {
        let sel = textView.selectedRange()
        let old = chrome.selection
        chrome.selection = sel
        guard let storage = textView.textStorage, storage.length > 0 else { return }
        for loc in [old.location, sel.location] {
            let line = engine.lineRange(containing: min(loc, storage.length))
            if let tr = textRange(line) { tlm.invalidateLayout(for: tr) }
        }
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        if replacementString == "@", range.length == 0 {
            let ns = textView.string as NSString
            let prevOK = range.location == 0 || [32, 10, 9].contains(Int(ns.character(at: range.location - 1)))
            pendingAt = prevOK ? range.location : nil
        }
        return true
    }

    func hasAt(_ at: Int) -> Bool {
        let ns = textView.string as NSString
        return at < ns.length && ns.character(at: at) == 64
    }

    func textDidChange(_ notification: Notification) {
        if let at = pendingAt {
            pendingAt = nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.hasAt(at) else { return }
                self.openPopover(replacing: NSRange(location: at, length: 1), existing: nil)
            }
        }
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let sel = textView.selectedRange()
        guard sel.length == 0, let e = ListContinuation.edit(for: textView.string as NSString, caret: sel.location, blockState: engine.blockState(at: sel.location)) else { return false }
        apply(e)
        return true
    }

    // MARK: Clicks

    /// Task circle -> toggle; date chip -> popover.
    func handleClick(index: Int, point: NSPoint) -> Bool {
        guard let storage = textView.textStorage else { return false }
        let ns = storage.string as NSString
        for i in [index, index - 1] where i >= 0 && i < storage.length {
            var eff = NSRange()
            if storage.attribute(.n62Task, at: i, effectiveRange: &eff) != nil, let e = TaskToggle.edit(for: ns, boxStart: eff.location) {
                apply(e)
                return true
            }
            if let kind = storage.attribute(.n62Chip, at: i, effectiveRange: &eff) as? String, kind == "date" {
                if chrome.isRevealed(eff) { return false }
                let existing = DateText.parse(ns.substring(with: eff))
                openPopover(replacing: eff, existing: existing)
                return true
            }
        }
        return false
    }

    // MARK: Popover

    var datePicker: NSDatePicker?
    var timePicker: NSDatePicker?
    var timeCheck: NSButton?

    func openPopover(replacing range: NSRange, existing: (date: Date, hasTime: Bool)?) {
        popover?.close()
        let s = DatePickSession(range: range, date: existing?.date ?? Date(), hasTime: existing?.hasTime ?? false)
        session = s
        let vc = NSViewController()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

        let quick = NSStackView()
        quick.spacing = 4
        for (i, title) in DateText.quickTitles.enumerated() {
            let b = NSButton(title: title, target: self, action: #selector(quickPressed(_:)))
            b.tag = i
            b.bezelStyle = .rounded
            b.controlSize = .small
            quick.addArrangedSubview(b)
        }
        stack.addArrangedSubview(quick)

        let dp = NSDatePicker()
        dp.datePickerStyle = .clockAndCalendar
        dp.datePickerElements = [.yearMonthDay]
        dp.locale = Locale(identifier: "cs_CZ")
        dp.dateValue = s.date
        dp.target = self
        dp.action = #selector(pickerChanged(_:))
        datePicker = dp
        stack.addArrangedSubview(dp)

        let row = NSStackView()
        row.spacing = 6
        let check = NSButton(checkboxWithTitle: String(localized: "popover.time"), target: self, action: #selector(pickerChanged(_:)))
        check.state = s.hasTime ? .on : .off
        timeCheck = check
        let tp = NSDatePicker()
        tp.datePickerStyle = .textFieldAndStepper
        tp.datePickerElements = [.hourMinute]
        tp.locale = Locale(identifier: "cs_CZ")
        tp.dateValue = s.date
        tp.target = self
        tp.action = #selector(pickerChanged(_:))
        tp.isEnabled = s.hasTime
        timePicker = tp
        row.addArrangedSubview(check)
        row.addArrangedSubview(tp)
        stack.addArrangedSubview(row)

        let actions = NSStackView()
        actions.spacing = 4
        let none = NSButton(title: String(localized: "popover.noTime"), target: self, action: #selector(noTime(_:)))
        let cancel = NSButton(title: String(localized: "popover.cancel"), target: self, action: #selector(cancelPressed(_:)))
        let done = NSButton(title: String(localized: "popover.done"), target: self, action: #selector(donePressed(_:)))
        done.keyEquivalent = "\r"
        for b in [none, cancel, done] { b.bezelStyle = .rounded; b.controlSize = .small; actions.addArrangedSubview(b) }
        stack.addArrangedSubview(actions)

        vc.view = stack
        let p = NSPopover()
        p.contentViewController = vc
        p.behavior = .transient
        p.delegate = self
        popover = p
        let anchor = frame(of: NSRange(location: range.location, length: max(1, min(range.length, 1)))) ?? NSRect(x: 40, y: 40, width: 8, height: 16)
        p.show(relativeTo: anchor, of: textView, preferredEdge: .maxY)
        // existing chip: keep the text as is until the user changes something; new `@`: nothing is written yet
    }

    private func commitSession() {
        guard let s = session else { return }
        let text = s.text
        let r = s.range
        guard r.location + r.length <= (textView.string as NSString).length else { return }
        apply(TextEdit(range: r, text: text, caret: r.location + (text as NSString).length))
        s.range = NSRange(location: r.location, length: (text as NSString).length)
    }

    @objc func quickPressed(_ sender: NSButton) {
        guard let s = session else { return }
        s.date = DateText.quick(sender.tag)
        syncPickers()
        commitSession()
        closePopover()
    }

    @objc func pickerChanged(_ sender: Any?) {
        guard let s = session, let dp = datePicker, let tp = timePicker, let check = timeCheck else { return }
        s.hasTime = check.state == .on
        tp.isEnabled = s.hasTime
        let cal = Calendar.current
        let d = cal.dateComponents([.year, .month, .day], from: dp.dateValue)
        var t = cal.dateComponents([.hour, .minute], from: tp.dateValue)
        t.year = d.year; t.month = d.month; t.day = d.day
        s.date = cal.date(from: t) ?? dp.dateValue
        commitSession()
    }

    @objc func noTime(_ sender: Any?) {
        session?.hasTime = false
        timeCheck?.state = .off
        timePicker?.isEnabled = false
        commitSession()
    }

    @objc func cancelPressed(_ sender: Any?) {
        // a freshly typed `@` is removed, an existing chip stays untouched
        if let s = session, s.range.length == 1 {
            apply(TextEdit(range: s.range, text: "", caret: s.range.location))
        }
        session = nil
        closePopover()
    }

    @objc func donePressed(_ sender: Any?) {
        commitSession()
        closePopover()
    }

    private func syncPickers() {
        guard let s = session else { return }
        datePicker?.dateValue = s.date
        timePicker?.dateValue = s.date
    }

    func closePopover() {
        popover?.close()
    }

    func popoverDidClose(_ notification: Notification) {
        // keep a typed `@` + chosen date; return the focus to the editor
        guard (notification.object as AnyObject?) === popover else { return }
        session = nil
        window?.makeFirstResponder(textView)
    }

    func demoChipPopover() {
        let ns = textView.string as NSString
        let r = ns.range(of: "@2026-12-11 09:30")
        guard r.location != NSNotFound else { return }
        textView.scrollRangeToVisible(r)
        textView.setSelectedRange(NSRange(location: r.location + r.length + 3, length: 0))
        if let p = frame(of: r) { _ = handleClick(index: r.location + 2, point: p.origin) }
    }

    /// Renders the window content (and the popover content, if shown) into a PNG. Used because
    /// `screencapture` needs a screen-recording permission that is not available in the build environment.
    func snapshot(to path: String) {
        guard let view = window?.contentView else { return }
        let scale: CGFloat = 2
        let size = view.bounds.size
        guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(NSColor.textBackgroundColor.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        view.layoutSubtreeIfNeeded()
        // y-flip into AppKit coordinates (layer render uses a top-left origin for flipped content)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        view.layer?.render(in: ctx)
        ctx.restoreGState()
        if let p = popover, p.isShown, let pv = p.contentViewController?.view {
            pv.layoutSubtreeIfNeeded()
            let ps = pv.fittingSize
            pv.frame = NSRect(origin: .zero, size: ps)
            pv.layoutSubtreeIfNeeded()
            let anchor = p.positioningRect
            let inWin = textView.convert(anchor, to: view)
            let origin = CGPoint(x: inWin.midX - ps.width / 2, y: inWin.maxY + 8)  // below the anchor in a flipped view
            ctx.saveGState()
            let box = CGRect(x: origin.x, y: size.height - origin.y - ps.height, width: ps.width, height: ps.height)
            ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 12, color: CGColor(gray: 0, alpha: 0.35))
            ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil)); ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.translateBy(x: box.minX, y: box.minY)
            let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = gc
            pv.displayIgnoringOpacity(NSRect(origin: .zero, size: ps), in: gc)
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()
        }
        guard let img = ctx.makeImage() else { return }
        let rep = NSBitmapImageRep(cgImage: img)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("snapshot written: \(path)")
    }

    // MARK: BenchHost

    var benchLength: Int { textView.textStorage?.length ?? 0 }
    var benchContentHeight: Double { Double(textView.frame.height) }

    func benchFlush() { flush() }

    private func flush() {
        textView.layoutSubtreeIfNeeded()
        window?.displayIfNeeded()
    }

    func benchLoad(_ text: String) {
        engine.load(text)
        flush()
    }

    func benchType(_ s: String, at offset: Int) {
        textView.setSelectedRange(NSRange(location: offset, length: 0))
        textView.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0))
        flush()
    }

    func benchDelete(length: Int, before offset: Int) {
        let r = NSRange(location: offset - length, length: length)
        if textView.shouldChangeText(in: r, replacementString: "") {
            textView.textStorage?.replaceCharacters(in: r, with: "")
            textView.didChangeText()
        }
        flush()
    }

    func benchScroll(to fraction: Double) {
        let clip = scrollView.contentView
        let maxY = max(0, textView.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: maxY * fraction))
        scrollView.reflectScrolledClipView(clip)
        flush()
    }
}
