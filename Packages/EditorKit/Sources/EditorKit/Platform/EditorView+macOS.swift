#if canImport(AppKit)
import AppKit
import SwiftUI
import ThemeKit

/// The `NSTextView` of the editor: it hands shortcuts and clicks to the controller before AppKit sees them.
final class EditorTextView: NSTextView {
    /// Returns `true` when the shortcut was used.
    var shortcutHandler: ((KeyChord) -> Bool)?
    /// Gets the insertion point index of a click; returns `true` when the click was used.
    /// A click with ⌘ held: gets the insertion point index and whether ⌥ is held too; returns `true` when it was
    /// used (a link was opened).
    var linkClickHandler: ((Int, Bool) -> Bool)?
    /// A plain click that left the caret at an index (a click on a date chip opens the date popover).
    var plainClickHandler: ((Int) -> Void)?
    /// True while AppKit tracks a click inside `mouseDown`: the layout under the pointer must stay as it is.
    var isTrackingMouse = false
    /// Told when the tracking of a click ended (the controller draws the lines it kept back).
    var endMouseTracking: (() -> Void)?
    var horizontalInsetProvider: ((CGFloat) -> CGFloat)?
    /// Takes files or an image that were pasted or dropped (at the range); returns `true` when it was used.
    var attachmentHandler: ((EditorAttachment, NSRange) -> Bool)?
    /// An extra submenu of the context menu, made when the menu opens.
    var contextMenuProvider: (@MainActor () -> EditorContextMenu?)?
    /// Items for the table at the caret, added to the context menu when it opens (none outside a table).
    var tableMenuProvider: (@MainActor () -> [EditorMenuItem])?

    private static let specialKeys: [UInt16: String] = [
        36: "return", 76: "return", 48: "tab", 126: "up", 125: "down", 51: "delete", 123: "left", 124: "right",
    ]

    private func chord(for event: NSEvent) -> KeyChord? {
        var modifiers = KeyModifiers()
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if let name = EditorTextView.specialKeys[event.keyCode] { return KeyChord(name, modifiers) }
        // The key as printed on it, with Shift and Option not applied (⌘⇧. is ".", not ">").
        guard let key = event.characters(byApplyingModifiers: []), !key.isEmpty else { return nil }
        return KeyChord(key, modifiers)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), let chord = chord(for: event), shortcutHandler?(chord) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // ⌥↑ and ⌥↓ are not key equivalents; Tab, Return and typing go through the delegate.
        let flags = event.modifierFlags
        if flags.contains(.option), !flags.contains(.command), let chord = chord(for: event) {
            if chord.key == "up" || chord.key == "down", shortcutHandler?(chord) == true { return }
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let index = characterIndexForInsertion(at: point)
        if flags.contains(.command), linkClickHandler?(index, flags.contains(.option)) == true { return }
        isTrackingMouse = true
        super.mouseDown(with: event)
        isTrackingMouse = false
        endMouseTracking?()
        let plain = flags.isDisjoint(with: [.command, .shift, .option, .control])
        if plain, event.clickCount == 1, isEditable, selectedRange().length == 0 {
            plainClickHandler?(selectedRange().location)
        }
    }

    // MARK: Cursor

    override func resetCursorRects() {
        super.resetCursorRects()
        for case let panel as any EditorFloatingPanel in subviews where !panel.isHidden {
            addCursorRect(panel.frame, cursor: .arrow)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if !setPanelCursor(for: event) { super.cursorUpdate(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        if !setPanelCursor(for: event) { super.mouseMoved(with: event) }
    }

    // MARK: Caret

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        // Inside AppKit's own rectangle, which it invalidates to erase the old caret.
        super.drawInsertionPoint(in: clipped(caretRect(in: rect), to: rect), color: color, turnedOn: flag)
    }

    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
        adjustInsertionIndicator()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        watchInsertionIndicator(subview)
    }

    // MARK: Attachments

    /// True when the pasteboard holds files, or an image and no text (a screenshot; a copied web page or table
    /// has both and stays text).
    private static func hasAttachment(_ pasteboard: NSPasteboard) -> Bool {
        let types = pasteboard.types ?? []
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return true }
        return !types.contains(.string) && (types.contains(.png) || types.contains(.tiff))
    }

    private static func attachment(from pasteboard: NSPasteboard) -> EditorAttachment? {
        guard hasAttachment(pasteboard) else { return nil }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return .files(urls)
        }
        if let data = pasteboard.data(forType: .png) { return .image(data, fileExtension: "png") }
        let tiff = pasteboard.data(forType: .tiff)
        let png = tiff.flatMap { NSBitmapImageRep(data: $0) }.flatMap {
            $0.representation(using: .png, properties: [:])
        }
        return png.map { .image($0, fileExtension: "png") }
    }

    override func paste(_ sender: Any?) {
        let payload = isEditable ? Self.attachment(from: .general) : nil
        if let payload, attachmentHandler?(payload, selectedRange()) == true { return }
        super.paste(sender)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if isEditable, attachmentHandler != nil, Self.hasAttachment(sender.draggingPasteboard) { return .copy }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if isEditable, attachmentHandler != nil, Self.hasAttachment(sender.draggingPasteboard) { return .copy }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if isEditable, let handler = attachmentHandler, let payload = Self.attachment(from: sender.draggingPasteboard) {
            let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
            if handler(payload, NSRange(location: index, length: 0)) { return true }
        }
        return super.performDragOperation(sender)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let inset = horizontalInsetProvider?(newSize.width), textContainerInset.width != inset {
            textContainerInset = NSSize(width: inset, height: textContainerInset.height)
        }
    }
}

/// Owns the text view and everything around it. `EditorView` creates one per editor.
@MainActor
final class EditorController: NSObject, NSTextViewDelegate, EditorBuffer {
    let scrollView = NSScrollView()
    let textView: EditorTextView
    let core: EditorCore
    var isApplying = false
    /// The text is not Markdown: no suggestions, chips, links or attachments (``EditorConfiguration/isPlainText``).
    var isPlainText: Bool { core.configuration.isPlainText }
    private var isProgrammatic = false
    /// Undo or redo changed the characters and no `textDidChange` has told the session yet: AppKit does not
    /// always send it for an undo, so the end of the undo reports the edit instead.
    private var undoEditPending = false
    var popup: CompletionPopupView?
    var completion: LinkCompletionContext?
    /// The badge whose list of colors is shown (instead of the suggestions of a link).
    var badgeSpan: BadgeSpan?
    /// The callout whose list of colors and icons is shown.
    var calloutSpan: CalloutSpan?
    var completionCheck: Task<Void, Never>?
    var datePopup: DatePopupView?
    var dateContext: DatePickContext?
    /// The next edit is the one that put a suggestion or a date into the text: no list is shown for it.
    var suppressCompletion = false
    var decorationTask: Task<Void, Never>?
    /// Some link has the orange color of an ambiguous one (a rendering attribute of the layout).
    var hasAmbiguousColors = false
    var invalidatedLines = Set<NSRange>()
    /// Redraws the date chips every minute (a time that has come turns the chip overdue).
    private var chipClock: MinuteTicker?
    /// The gutter with the line numbers; it is created when they are first shown.
    private var lineNumbers: LineNumberRulerView?
    /// Where the lines start, for the scrolling together with the preview; built when it is needed, dropped when
    /// the text changes.
    private var scrollIndex: LineIndex?
    /// Scrolling by `scroll(toTopLine:)` is not reported for a moment (the scroll comes back as bounds changes).
    private var scrollSuppressedUntil = Date.distantPast

    init(session: EditorSession, configuration: EditorConfiguration, appearance: Appearance) {
        textView = EditorTextView(usingTextLayoutManager: true)
        core = EditorCore(
            storage: textView.textStorage ?? NSTextStorage(), session: session, configuration: configuration,
            appearance: appearance)
        super.init()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        // The window draws its own top bar over the whole width: the text never goes under a title bar.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets()
        scrollView.drawsBackground = true
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipDidScroll), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(textStorageChanged), name: NSTextStorage.didProcessEditingNotification,
            object: textView.textStorage)
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(undoManagerDidUndoOrRedo(_:)), name: name, object: nil)
        }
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
        textView.delegate = self
        textView.textLayoutManager?.delegate = core.fragmentFactory
        chipClock = MinuteTicker { [weak self] in
            guard let self else { return false }
            textView.needsDisplay = true
            return true
        }
        textView.setAccessibilityLabel(String(localized: "editor.accessibility.label", bundle: .module))
        textView.endMouseTracking = { [weak self] in self?.flushInvalidatedLines() }
        textView.shortcutHandler = { [weak self] chord in self?.handle(chord) ?? false }
        textView.horizontalInsetProvider = { [weak self] width in
            guard let core = self?.core else { return 24 }
            let margin = core.configuration.horizontalMargin ?? 24
            // The gutter has its own space left of the numbers: the text starts close to it.
            return core.horizontalInset(forWidth: width, minimum: core.configuration.showsLineNumbers ? 6 : margin)
        }
        textView.linkClickHandler = { [weak self] index, newTab in
            self?.core.session.openLink(at: index, inNewTab: newTab) ?? false
        }
        textView.plainClickHandler = { [weak self] index in
            self?.showDatePopup(forClickAt: index)
            self?.showBadgeMenu(forClickAt: index)
            self?.showCalloutMenu(forClickAt: index)
        }
        textView.contextMenuProvider = { [weak self] in self?.core.configuration.contextMenu?() }
        textView.tableMenuProvider = { [weak self] in
            guard let self, !self.isPlainText else { return [] }
            return EditorTableMenu.items(for: self.core.session)
        }
        textView.registerForDraggedTypes([.fileURL, .png, .tiff])
        textView.attachmentHandler = { [weak self] payload, range in
            self?.insertAttachment(payload, replacing: range) ?? false
        }
        core.clipboardURL = { EditorController.pasteboardURL() }
        applyStyle()
        applyLineNumbers()
        session.attach(self)
    }

    private static func pasteboardURL() -> String? {
        guard
            let string = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
            let url = URL(string: string), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
            !string.contains(" ")
        else { return nil }
        return string
    }

    /// SwiftUI may give the same view another session.
    func use(_ session: EditorSession) {
        core.rebind(to: session, buffer: self)
    }

    func update(configuration: EditorConfiguration, appearance: Appearance) {
        if core.update(configuration: configuration, appearance: appearance) {
            applyStyle()
            applyLineNumbers()
        }
        textView.isEditable = configuration.isEditable
        core.session.find.isEditable = configuration.isEditable
    }

    /// Shows or hides the gutter (⌘ the setting of the editor) and gives it the colors of the theme.
    private func applyLineNumbers() {
        guard core.configuration.showsLineNumbers else {
            scrollView.rulersVisible = false
            return
        }
        if let lineNumbers {
            lineNumbers.update(style: core.style)
        } else {
            let ruler = LineNumberRulerView(scrollView: scrollView, textView: textView, style: core.style)
            scrollView.hasVerticalRuler = true
            scrollView.verticalRulerView = ruler
            lineNumbers = ruler
        }
        scrollView.rulersVisible = true
    }

    private func applyStyle() {
        let style = core.style
        // Setting the font of a text view sets it on all the text and so wipes the fonts of headings and
        // emphasis; the restyle of the highlighting has put the base font on the text already. Only an empty
        // view needs it (for the first characters typed).
        if textView.textStorage?.length == 0 { textView.font = style.baseFont }
        textView.backgroundColor = style.backgroundColor
        scrollView.backgroundColor = style.backgroundColor
        // The scrollers, the menus and the popovers of the editor follow the surface, not the window.
        scrollView.appearance = NSAppearance(named: style.appearance == .dark ? .darkAqua : .aqua)
        textView.insertionPointColor = style.cursorColor
        textView.selectedTextAttributes = [.backgroundColor: style.selectionColor]
        textView.typingAttributes = style.baseAttributes
        // The extra line fragment after a final newline is laid out with the default paragraph style of the view
        // whenever the last paragraph is laid out again with the caret elsewhere (the selection invalidates the
        // lines it leaves and enters). Without the minimum line height it would be shorter than the other lines,
        // sit higher and put the number of the last line over the number before it.
        textView.defaultParagraphStyle = style.lineStyle
        let vertical = core.configuration.verticalMargin ?? 16
        if let inset = textView.horizontalInsetProvider?(textView.frame.width) {
            textView.textContainerInset = NSSize(width: inset, height: vertical)
        } else {
            textView.textContainerInset = NSSize(width: textView.textContainerInset.width, height: vertical)
        }
    }

    // MARK: Editing

    private func setSelection(_ range: NSRange) { textView.setSelectedRange(range) }

    /// Applies an edit like a user edit: undoable, and the session learns about it. `keeping` is the selection
    /// that stays (mapped through the edit) instead of `edit.selection`.
    func apply(_ edit: TextEdit, keeping selection: NSRange? = nil) {
        // A key that only moves the selection changes no text: no edit, nothing unsaved.
        if edit.range.length == 0 && edit.replacement.isEmpty {
            setSelection(edit.selection)
            return
        }
        isApplying = true
        defer { isApplying = false }
        guard textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textView.textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        textView.didChangeText()
        if let selection {
            let start = edit.map(selection.location)
            textView.setSelectedRange(
                NSRange(location: start, length: max(0, edit.map(selection.location + selection.length) - start)))
        } else {
            textView.setSelectedRange(edit.selection)
        }
    }

    /// Pasted or dropped files and images become attachments of the note; the link replaces `range`.
    private func insertAttachment(_ attachment: EditorAttachment, replacing range: NSRange) -> Bool {
        guard !textView.hasMarkedText(), !isPlainText,
            let edit = core.session.attachmentEdit(for: attachment, replacing: range)
        else { return false }
        apply(edit)
        return true
    }

    private func run(_ command: EditorCommand) -> Bool {
        guard !textView.hasMarkedText(), textView.isEditable else { return false }
        guard let edit = core.edit(for: command, selection: textView.selectedRange()) else { return false }
        apply(edit)
        return true
    }

    private func handle(_ chord: KeyChord) -> Bool {
        guard let command = EditorKeyMap.command(for: chord) else { return false }
        return run(command)
    }

    // MARK: NSTextViewDelegate

    func textViewDidChangeSelection(_ notification: Notification) {
        if popup != nil { validateCompletion() }
        if datePopup != nil { validateDate() }
        lineNumbers?.selectionDidChange()
        core.session.find.selectionDidChange()
        core.selectionDidChange(to: textView.selectedRange()) { [weak self] line in
            self?.invalidateLine(line)
        }
    }

    func textDidChange(_ notification: Notification) {
        if !isProgrammatic {
            undoEditPending = false
            let undoing = textView.undoManager.map { $0.isUndoing || $0.isRedoing } ?? false
            core.session.userDidEdit(undoing: undoing)
            scheduleCompletionCheck()
        }
        scheduleLinkDecoration()
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }

    func textView(
        _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?
    ) -> Bool {
        guard !isApplying, !isProgrammatic, let typed = replacementString, typed.count == 1, !textView.hasMarkedText(),
            EditorCommands.isPairCharacter(typed)
        else { return true }
        guard let edit = core.edit(for: .typed(typed), selection: affectedCharRange) else { return true }
        apply(edit)
        return false
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if datePopup != nil, handleDateCommand(commandSelector) { return true }
        if popup != nil, handleCompletionCommand(commandSelector) { return true }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)): return run(.newline)
        case #selector(NSResponder.insertTab(_:)): return run(.indent)
        case #selector(NSResponder.insertBacktab(_:)): return run(.outdent)
        case #selector(NSResponder.deleteBackward(_:)): return run(.deleteBackward)
        case #selector(NSResponder.cancelOperation(_:)):
            // Esc closes the search bar also when the keyboard is in the text.
            guard core.session.find.isVisible else { return false }
            core.session.find.close()
            return true
        default: return false
        }
    }

    // MARK: EditorBuffer

    func applyUserEdit(_ edit: TextEdit) {
        apply(edit, keeping: textView.selectedRange())
    }

    var text: String { textView.string }

    func replace(_ range: NSRange, with replacement: String) {
        guard let storage = textView.textStorage else { return }
        let selection = textView.selectedRange()
        isProgrammatic = true
        storage.replaceCharacters(in: range, with: replacement)
        isProgrammatic = false
        // The edit comes from the disk, not from the user: it is not part of the undo history.
        textView.undoManager?.removeAllActions()
        let diff = TextDiff(range: range, replacement: replacement)
        let start = diff.map(selection.location)
        textView.setSelectedRange(
            NSRange(location: start, length: max(0, diff.map(selection.location + selection.length) - start)))
    }

    func load(_ text: String) {
        hideCompletion()
        hideDate()
        scheduleLinkDecoration()
        isProgrammatic = true
        core.highlight.load(text)
        isProgrammatic = false
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
    }

    func applyCommand(_ edit: TextEdit) {
        apply(edit)
    }

    func currentSelection() -> NSRange? {
        textView.selectedRange()
    }

    func linksDidChange() {
        scheduleLinkDecoration()
    }

    // MARK: Scrolling together with the preview

    @objc private func textStorageChanged() {
        scrollIndex = nil
        // Only when the characters changed (not the highlighting), and after the edit is done: the search reads the
        // text and draws over it.
        guard textView.textStorage?.editedMask.contains(.editedCharacters) == true else { return }
        if !isProgrammatic, let manager = textView.undoManager, manager.isUndoing || manager.isRedoing {
            undoEditPending = true
        }
        Task { @MainActor [weak self] in self?.core.session.find.textDidChange() }
    }

    /// An undo or redo whose edit no `textDidChange` reported: the session hears of it here, so that it is dirty
    /// and knows the text came from undo (``EditorSession/userDidEdit(undoing:)``).
    @objc private func undoManagerDidUndoOrRedo(_ notification: Notification) {
        guard undoEditPending, notification.object as AnyObject? === textView.undoManager else { return }
        undoEditPending = false
        core.session.userDidEdit(undoing: true)
        scheduleLinkDecoration()
    }

    @objc private func clipDidScroll() {
        guard Date() >= scrollSuppressedUntil, core.session.onScroll != nil else { return }
        core.session.onScroll?(topLine())
    }

    private func lines() -> LineIndex {
        if let scrollIndex { return scrollIndex }
        let built = LineIndex(textView.string as NSString)
        scrollIndex = built
        return built
    }

    /// The source line at the top of the view: the number of the paragraph (a source line is one layout fragment)
    /// and how far into it the top edge is.
    func topLine() -> Double {
        guard let manager = textView.textLayoutManager, let content = manager.textContentManager else { return 0 }
        let origin = textView.textContainerOrigin
        let y = max(0, textView.visibleRect.minY - origin.y)
        guard let fragment = manager.textLayoutFragment(for: NSPoint(x: 0, y: y)) else { return 0 }
        let frame = fragment.layoutFragmentFrame
        let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        let fraction = frame.height > 0 ? min(max((y - frame.minY) / frame.height, 0), 1) : 0
        return Double(lines().line(at: offset)) + Double(fraction)
    }

    func scroll(toTopLine line: Double) {
        guard line.isFinite, line >= 0, let manager = textView.textLayoutManager,
            let content = manager.textContentManager
        else { return }
        let index = lines()
        let whole = min(Int(line), max(index.count - 1, 0))
        let fraction = whole == Int(line) ? line - Double(whole) : 0
        guard
            let location = content.location(content.documentRange.location, offsetBy: index.start(ofLine: whole)),
            let fragment = manager.textLayoutFragment(for: location)
        else { return }
        manager.ensureLayout(for: NSTextRange(location: location))
        let frame = fragment.layoutFragmentFrame
        let top = frame.minY + CGFloat(fraction) * frame.height + textView.textContainerOrigin.y
        let clip = scrollView.contentView
        let maximum = max(0, textView.frame.height - clip.bounds.height)
        let target = min(max(0, top), maximum)
        guard abs(clip.bounds.origin.y - target) > 0.5 else { return }
        scrollSuppressedUntil = Date().addingTimeInterval(0.4)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        scrollView.reflectScrolledClipView(clip)
    }

    func reveal(_ range: NSRange) {
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        textView.showFindIndicator(for: range)
    }
}

/// The editor as a SwiftUI view (macOS). `session` says what is shown and learns what changes; the app saves
/// when the session asks for it.
public struct EditorView: NSViewRepresentable {
    public let session: EditorSession
    public var configuration: EditorConfiguration
    /// Another view is drawn over the editor (the preview alone): the editor is hidden for AppKit as well. A view that
    /// is only transparent keeps its cursor rects, and its I-beam fights with the cursor of the view above it.
    public var isObscured = false

    @Environment(\.colorScheme) private var colorScheme

    public init(session: EditorSession, configuration: EditorConfiguration = EditorConfiguration()) {
        self.session = session
        self.configuration = configuration
    }

    /// The surface of the note can differ from the window (`EditorConfiguration.appearance`).
    private var resolvedAppearance: Appearance { configuration.appearance ?? (colorScheme == .dark ? .dark : .light) }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> NSScrollView {
        let controller = EditorController(
            session: session, configuration: configuration, appearance: resolvedAppearance)
        context.coordinator.controller = controller
        controller.scheduleLinkDecoration()
        controller.textView.isEditable = configuration.isEditable
        session.find.isEditable = configuration.isEditable
        return controller.scrollView
    }

    public func updateNSView(_ view: NSScrollView, context: Context) {
        view.isHidden = isObscured
        context.coordinator.controller?.use(session)
        context.coordinator.controller?.update(
            configuration: configuration, appearance: resolvedAppearance)
    }

    public static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) {
        if let controller = coordinator.controller { controller.core.session.detach(controller) }
    }

    @MainActor
    public final class Coordinator {
        var controller: EditorController?
    }
}
#endif
