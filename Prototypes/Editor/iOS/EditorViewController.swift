import UIKit

final class EditorViewController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate, UIPopoverPresentationControllerDelegate, BenchHost {
    let textView = UITextView(usingTextLayoutManager: true)
    let chrome = EditorChrome()
    lazy var factory = FragmentFactory(chrome: chrome)
    lazy var engine: HighlightEngine = {
        let storage = (textView.textLayoutManager?.textContentManager as? NSTextContentStorage)?.textStorage ?? textView.textStorage
        return HighlightEngine(storage: storage)
    }()
    var session: DatePickSession?
    var pendingAt: Int?
    private var savedSelection = NSRange(location: 0, length: 0)
    private weak var datePopover: DatePopoverViewController?

    var args: [String] { Array(CommandLine.arguments.dropFirst()) }
    func value(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        textView.frame = view.bounds
        textView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        textView.backgroundColor = .systemBackground
        textView.font = Theme.font()
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.delegate = self
        view.addSubview(textView)
        textView.textLayoutManager?.delegate = factory
        _ = engine
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        textView.addGestureRecognizer(tap)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let text: String
        if let path = value("--file"), let s = try? String(contentsOfFile: path, encoding: .utf8) {
            text = s
        } else if let url = Bundle.main.url(forResource: "demo", withExtension: "md"), let s = try? String(contentsOf: url, encoding: .utf8) {
            text = s
        } else { text = "# Prázdný prototyp\n" }

        if let out = value("--bench-out") {
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
                let os = UIDevice.current.systemVersion
                Bench.run(host: self, text: text, label: "iOS Simulator \(os), \(UIDevice.current.model)") { report in
                    try? report.write(toFile: out, atomically: true, encoding: .utf8)
                    print(report)
                    print("BENCH DONE")
                }
            }
            return
        }
        engine.load(text)
        if args.contains("--keyboard") { textView.becomeFirstResponder() }
        if args.contains("--selftest") {
            Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { _ in SelfTest.run(self) }
        }
        if args.contains("--demo-popover") {
            Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { _ in self.demoChipPopover() }
        }
        if args.contains("--demo-at") {
            Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { _ in self.demoAtPopover() }
        }
    }
    private var started = false

    // MARK: Helpers

    var tlm: NSTextLayoutManager { textView.textLayoutManager! }

    func textRange(_ r: NSRange) -> NSTextRange? {
        let cm = tlm.textContentManager!
        guard let s = cm.location(cm.documentRange.location, offsetBy: r.location),
              let e = cm.location(s, offsetBy: r.length) else { return nil }
        return NSTextRange(location: s, end: e)
    }

    func uiRange(_ r: NSRange) -> UITextRange? {
        guard let s = textView.position(from: textView.beginningOfDocument, offset: r.location),
              let e = textView.position(from: s, offset: r.length) else { return nil }
        return textView.textRange(from: s, to: e)
    }

    func rect(of r: NSRange) -> CGRect {
        guard let ur = uiRange(r) else { return .zero }
        return textView.firstRect(for: ur)
    }

    func apply(_ e: TextEdit) {
        guard let r = uiRange(e.range) else { return }
        textView.replace(r, withText: e.text)
        if e.caret >= 0 { textView.selectedRange = NSRange(location: e.caret, length: 0) }
    }

    // MARK: UITextViewDelegate

    func textViewDidChangeSelection(_ tv: UITextView) {
        let old = chrome.selection
        chrome.selection = tv.selectedRange
        guard tv.textStorage.length > 0 else { return }
        for loc in [old.location, tv.selectedRange.location] {
            let line = engine.lineRange(containing: min(loc, tv.textStorage.length))
            if let tr = textRange(line) { tlm.invalidateLayout(for: tr) }
        }
    }

    func textView(_ tv: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if text == "\n", range.length == 0,
           let e = ListContinuation.edit(for: tv.text as NSString, caret: range.location, blockState: engine.blockState(at: range.location)) {
            apply(e)
            return false
        }
        if text == "@", range.length == 0 {
            let ns = tv.text as NSString
            let prevOK = range.location == 0 || [32, 10, 9].contains(Int(ns.character(at: range.location - 1)))
            pendingAt = prevOK ? range.location : nil
        }
        return true
    }

    func textViewDidChange(_ tv: UITextView) {
        // any further edit invalidates a popover request that is still waiting
        pendingPopover?.cancel()
        pendingPopover = nil
        if let at = pendingAt {
            pendingAt = nil
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let ns = self.textView.text as NSString
                // the target must still be the `@` that triggered the request
                guard at < ns.length, ns.character(at: at) == 64 else { return }
                self.presentPopover(replacing: NSRange(location: at, length: 1), existing: nil)
            }
            pendingPopover = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.popoverDelay, execute: work)
        }
    }

    /// Delay so that the popover is presented after the keyboard animation.
    static let popoverDelay = 0.6
    private var pendingPopover: DispatchWorkItem?

    // MARK: Taps (task circle, chip)

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        savedSelection = textView.selectedRange
        return true
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: textView)
        if handleTap(at: p) {
            // the text view's own tap moved the caret; put it back so a chip stays a chip
            let s = savedSelection
            DispatchQueue.main.async { self.textView.selectedRange = s }
        }
    }

    /// Returns true when the tap hit a task circle or a date chip.
    @discardableResult
    func handleTap(at point: CGPoint) -> Bool {
        let storage = engine.storage
        guard let index = hitIndex(at: point) else { return false }
        let ns = storage.string as NSString
        for i in [index, index - 1] where i >= 0 && i < storage.length {
            var eff = NSRange()
            if storage.attribute(.n62Task, at: i, effectiveRange: &eff) != nil, let e = TaskToggle.edit(for: ns, boxStart: eff.location) {
                apply(e)
                return true
            }
            if let kind = storage.attribute(.n62Chip, at: i, effectiveRange: &eff) as? String, kind == "date" {
                if chrome.isRevealed(eff) { return false }
                presentPopover(replacing: eff, existing: DateText.parse(ns.substring(with: eff)))
                return true
            }
        }
        return false
    }

    /// Character index under `point` (text view coordinates) via TextKit 2 layout fragments.
    func hitIndex(at point: CGPoint) -> Int? {
        let inset = textView.textContainerInset
        let p = CGPoint(x: point.x - inset.left, y: point.y - inset.top)
        guard let frag = tlm.textLayoutFragment(for: p), let start = frag.textElement?.elementRange?.location else { return nil }
        let base = tlm.offset(from: tlm.documentRange.location, to: start)
        let local = CGPoint(x: p.x - frag.layoutFragmentFrame.minX, y: p.y - frag.layoutFragmentFrame.minY)
        for lf in frag.textLineFragments where lf.typographicBounds.contains(local) {
            return base + lf.characterIndex(for: CGPoint(x: local.x - lf.typographicBounds.minX, y: local.y - lf.typographicBounds.minY))
        }
        return nil
    }

    // MARK: Popover

    func presentPopover(replacing range: NSRange, existing: (date: Date, hasTime: Bool)?) {
        datePopover?.dismiss(animated: false)
        let s = DatePickSession(range: range, date: existing?.date ?? Date(), hasTime: existing?.hasTime ?? false)
        session = s
        let vc = DatePopoverViewController(session: s)
        vc.onChange = { [weak self] in self?.commitSession() }
        vc.onDone = { [weak self] in self?.commitSession(); self?.dismissPopover() }
        vc.onCancel = { [weak self] in
            if let s = self?.session, s.range.length == 1 { self?.apply(TextEdit(range: s.range, text: "", caret: s.range.location)) }
            self?.dismissPopover()
        }
        vc.modalPresentationStyle = .popover
        let pc = vc.popoverPresentationController!
        pc.sourceView = textView
        var anchor = rect(of: NSRange(location: range.location, length: 1))
        if anchor.isEmpty { anchor = CGRect(x: 40, y: 40, width: 4, height: 18) }
        pc.sourceRect = anchor
        pc.permittedArrowDirections = [.up, .down]
        pc.delegate = self
        datePopover = vc
        present(vc, animated: false)
    }

    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    func dismissPopover() {
        datePopover?.dismiss(animated: true)
        session = nil
    }

    func commitSession() {
        guard let s = session else { return }
        let text = s.text
        guard s.range.location + s.range.length <= (textView.text as NSString).length else { return }
        apply(TextEdit(range: s.range, text: text, caret: -1))
        s.range = NSRange(location: s.range.location, length: (text as NSString).length)
    }

    func demoChipPopover() {
        let ns = textView.text as NSString
        let r = ns.range(of: "@2026-12-11 09:30")
        guard r.location != NSNotFound else { return }
        let f = rect(of: r)
        _ = handleTap(at: CGPoint(x: f.minX + 12, y: f.midY))
    }

    func demoAtPopover() {
        // types a fresh `@` on a new task line near the top (the caret must be visible for the screenshot)
        textView.becomeFirstResponder()
        let ns = textView.text as NSString
        let at = ns.range(of: "- [ ] Zavolat").location
        textView.selectedRange = NSRange(location: at, length: 0)
        textView.insertText("- [ ] Nový úkol \n")
        textView.selectedRange = NSRange(location: at + 16, length: 0)
        // programmatic insertText skips the delegate that UIKit calls for keyboard input
        if textView(textView, shouldChangeTextIn: textView.selectedRange, replacementText: "@") { textView.insertText("@") }
        if pendingAt != nil { textViewDidChange(textView) }
    }

    // MARK: BenchHost

    var benchLength: Int { engine.storage.length }
    var benchContentHeight: Double { Double(textView.contentSize.height) }

    func benchFlush() { flush() }

    private func flush() {
        textView.layoutIfNeeded()
        let r = UIGraphicsImageRenderer(size: textView.bounds.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
        _ = r.image { _ in textView.drawHierarchy(in: textView.bounds, afterScreenUpdates: true) }
    }

    func benchLoad(_ text: String) {
        engine.load(text)
        flush()
    }

    func benchType(_ s: String, at offset: Int) {
        textView.selectedRange = NSRange(location: offset, length: 0)
        textView.insertText(s)
        flush()
    }

    func benchDelete(length: Int, before offset: Int) {
        textView.selectedRange = NSRange(location: offset - length, length: length)
        textView.deleteBackward()
        flush()
    }

    func benchScroll(to fraction: Double) {
        let maxY = max(0, textView.contentSize.height - textView.bounds.height)
        textView.setContentOffset(CGPoint(x: 0, y: maxY * fraction), animated: false)
        flush()
    }
}

final class DatePopoverViewController: UIViewController {
    let session: DatePickSession
    var onChange: (() -> Void)?
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?
    let datePicker = UIDatePicker()
    let timePicker = UIDatePicker()
    let timeSwitch = UISwitch()

    init(session: DatePickSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 340, height: UIDevice.current.userInterfaceIdiom == .pad ? 520 : 330)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func button(_ title: String, _ action: @escaping () -> Void) -> UIButton {
        var c = UIButton.Configuration.gray()
        c.title = title
        c.buttonSize = .small
        c.cornerStyle = .capsule
        return UIButton(configuration: c, primaryAction: UIAction { _ in action() })
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let locale = Locale(identifier: "cs_CZ")

        let quick = UIStackView()
        quick.spacing = 6
        quick.distribution = .fillProportionally
        for (i, t) in DateText.quickTitles.enumerated() {
            quick.addArrangedSubview(button(t) { [unowned self] in
                session.date = DateText.quick(i)
                onChange?(); sync(); onDone?()
            })
        }

        datePicker.datePickerMode = .date
        // .inline spins in a layout loop when the popover is squeezed between caret and keyboard (observed, 100 % CPU)
        datePicker.preferredDatePickerStyle = UIDevice.current.userInterfaceIdiom == .pad ? .inline : .wheels
        datePicker.locale = locale
        datePicker.date = session.date
        datePicker.addAction(UIAction { [unowned self] _ in changed() }, for: .valueChanged)

        timePicker.datePickerMode = .time
        timePicker.preferredDatePickerStyle = .compact
        timePicker.locale = locale
        timePicker.date = session.date
        timePicker.isEnabled = session.hasTime
        timePicker.addAction(UIAction { [unowned self] _ in changed() }, for: .valueChanged)
        timeSwitch.isOn = session.hasTime
        timeSwitch.addAction(UIAction { [unowned self] _ in changed() }, for: .valueChanged)
        let label = UILabel(); label.text = String(localized: "popover.time")
        let timeRow = UIStackView(arrangedSubviews: [label, timeSwitch, timePicker, UIView()])
        timeRow.spacing = 10
        timeRow.alignment = .center

        let actions = UIStackView(arrangedSubviews: [
            button(String(localized: "popover.noTime")) { [unowned self] in session.hasTime = false; sync(); onChange?() },
            button(String(localized: "popover.cancel")) { [unowned self] in onCancel?() },
            button(String(localized: "popover.done")) { [unowned self] in onDone?() },
        ])
        actions.spacing = 6

        let stack = UIStackView(arrangedSubviews: [quick, actions, timeRow, datePicker])
        stack.axis = .vertical
        stack.spacing = 8
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -12),
        ])
    }

    func sync() {
        datePicker.date = session.date
        timePicker.date = session.date
        timeSwitch.isOn = session.hasTime
        timePicker.isEnabled = session.hasTime
    }

    func changed() {
        let cal = Calendar.current
        session.hasTime = timeSwitch.isOn
        timePicker.isEnabled = session.hasTime
        let d = cal.dateComponents([.year, .month, .day], from: datePicker.date)
        var t = cal.dateComponents([.hour, .minute], from: timePicker.date)
        t.year = d.year; t.month = d.month; t.day = d.day
        session.date = cal.date(from: t) ?? datePicker.date
        onChange?()
    }
}
