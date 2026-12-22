#if canImport(UIKit) && !canImport(AppKit)
import SwiftUI
import ThemeKit
import UIKit

/// The `UITextView` of the editor: hardware keyboard shortcuts and the line width.
final class EditorTextView: UITextView {
    /// Returns `true` when the shortcut was used.
    var shortcutHandler: ((KeyChord) -> Bool)?
    /// Whether the editor does something with the shortcut here. A key command that does nothing must not take
    /// the key from the system (Tab would insert no tab).
    var shortcutAvailability: ((KeyChord) -> Bool)?
    var horizontalInsetProvider: ((CGFloat) -> CGFloat)?

    private static let inputNames: [String: String] = [
        UIKeyCommand.inputUpArrow: "up", UIKeyCommand.inputDownArrow: "down", UIKeyCommand.inputLeftArrow: "left",
        UIKeyCommand.inputRightArrow: "right", "\t": "tab", "\r": "return",
        "\u{8}": "delete",
    ]

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        for binding in EditorKeyMap.bindings {
            // Typing a new line goes through the delegate; the hardware Tab and the shortcuts come here.
            if binding.chord.key == "return", binding.chord.modifiers.isEmpty { continue }
            var flags: UIKeyModifierFlags = []
            if binding.chord.modifiers.contains(.command) { flags.insert(.command) }
            if binding.chord.modifiers.contains(.shift) { flags.insert(.shift) }
            if binding.chord.modifiers.contains(.option) { flags.insert(.alternate) }
            if binding.chord.modifiers.contains(.control) { flags.insert(.control) }
            let input: String
            switch binding.chord.key {
            case "up": input = UIKeyCommand.inputUpArrow
            case "down": input = UIKeyCommand.inputDownArrow
            case "left": input = UIKeyCommand.inputLeftArrow
            case "right": input = UIKeyCommand.inputRightArrow
            case "tab": input = "\t"
            case "return": input = "\r"
            case "delete": input = "\u{8}"
            default: input = binding.chord.key
            }
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(handleShortcut(_:)))
            command.wantsPriorityOverSystemBehavior = true
            // The title is what the menu of the hardware keyboard (⌘ held) lists.
            if let key = EditorKeyMap.discoverabilityKey(for: binding.command) {
                command.discoverabilityTitle = NSLocalizedString(key, bundle: .module, comment: "")
            }
            commands.append(command)
        }
        return commands
    }

    private func chord(of command: UIKeyCommand) -> KeyChord? {
        guard let input = command.input else { return nil }
        var modifiers = KeyModifiers()
        if command.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if command.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if command.modifierFlags.contains(.alternate) { modifiers.insert(.option) }
        if command.modifierFlags.contains(.control) { modifiers.insert(.control) }
        return KeyChord(EditorTextView.inputNames[input] ?? input, modifiers)
    }

    @objc func handleShortcut(_ sender: UIKeyCommand) {
        guard let chord = chord(of: sender) else { return }
        if shortcutHandler?(chord) != true, chord.key == "tab", chord.modifiers.isEmpty {
            // Nothing for the editor to do: the key does what it does without the editor.
            insertText("\t")
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(handleShortcut(_:)) {
            guard let command = sender as? UIKeyCommand, let chord = chord(of: command) else { return false }
            return shortcutAvailability?(chord) ?? false
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let inset = horizontalInsetProvider?(bounds.width), textContainerInset.left != inset {
            textContainerInset = UIEdgeInsets(top: 16, left: inset, bottom: 16, right: inset)
        }
    }
}

/// Owns the text view and everything around it. `EditorView` creates one per editor.
@MainActor
final class EditorController: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, EditorBuffer {
    let textView: EditorTextView
    let core: EditorCore
    private var isApplying = false
    private var isProgrammatic = false
    private var changeCount = 0
    /// Redraws the date chips every minute (a time that has come turns the chip overdue).
    private var chipClock: MinuteTicker?
    private let accessoryBar = AccessoryBar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
    private var keyboardObservers: [ObserverBag] = []

    init(session: EditorSession, configuration: EditorConfiguration, appearance: Appearance) {
        textView = EditorTextView(usingTextLayoutManager: true)
        core = EditorCore(
            storage: textView.textStorage, session: session, configuration: configuration, appearance: appearance)
        super.init()
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.delegate = self
        textView.textLayoutManager?.delegate = core.fragmentFactory
        chipClock = MinuteTicker { [weak self] in
            guard let self else { return false }
            textView.setNeedsDisplay()
            return true
        }
        textView.accessibilityLabel = String(localized: "editor.accessibility.label", bundle: .module)
        textView.shortcutHandler = { [weak self] chord in self?.handle(chord) ?? false }
        textView.shortcutAvailability = { [weak self] chord in self?.canHandle(chord) ?? false }
        textView.horizontalInsetProvider = { [weak self] width in
            self?.core.horizontalInset(forWidth: width, minimum: 16) ?? 16
        }
        core.clipboardURL = {
            guard let url = UIPasteboard.general.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                return nil
            }
            return url.absoluteString
        }
        // The availability of the buttons is a guess while the tokenizer works; it is asked again when it is done.
        core.highlight.onFullyStyled = { [weak self] in self?.refreshBar() }
        accessoryBar.perform = { [weak self] action in self?.perform(action) }
        accessoryBar.pickDate = { [weak self] in self?.pickTypedDate() }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedText(_:)))
        tap.delegate = self
        // The text view keeps its own touches (caret, selection, links); the tap only looks.
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        textView.addGestureRecognizer(tap)
        keyboardObservers.append(
            HardwareKeyboard.observe { [weak self] in self?.updateAccessoryBar() })
        let undoNotifications: [Notification.Name] = [
            .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange, .NSUndoManagerDidCloseUndoGroup,
        ]
        for name in undoNotifications {
            let center = NotificationCenter.default
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
                MainActor.assumeIsolated { self?.undoStateChanged(in: sender) }
            }
            keyboardObservers.append(ObserverBag([token]))
        }
        applyStyle()
        updateAccessoryBar()
        session.attach(self)
    }

    /// SwiftUI may give the same view another session.
    func use(_ session: EditorSession) {
        core.rebind(to: session, buffer: self)
    }

    func update(configuration: EditorConfiguration, appearance: Appearance) {
        // Another size of the text moves every line: the place in the note is taken before and put back after.
        let place = configuration.fontSize != core.configuration.fontSize ? currentPlace() : nil
        if core.update(configuration: configuration, appearance: appearance) { applyStyle() }
        textView.isEditable = configuration.isEditable
        if let place { restore(place) }
    }

    /// The place in the note: the caret while it is on screen, otherwise the first character shown, and how far
    /// below the top of the view it is. `nil` at the very top, which stays the top by itself.
    func currentPlace() -> (index: Int, distance: CGFloat)? {
        let top = textView.contentOffset.y + textView.adjustedContentInset.top
        guard top > 0, textView.bounds.height > 0 else { return nil }
        let bottom = textView.contentOffset.y + textView.bounds.height - textView.adjustedContentInset.bottom
        var index = textView.selectedRange.location
        var rect = caretRect(at: index)
        if rect.map({ $0.minY < textView.contentOffset.y || $0.minY >= bottom }) ?? true {
            let y = top + 1 - textView.textContainerInset.top
            guard let first = textView.textLayoutManager?.firstIndex(atHeight: y) else { return nil }
            index = first
            rect = caretRect(at: first)
        }
        return rect.map { (index, $0.minY - textView.contentOffset.y) }
    }

    private func restore(_ place: (index: Int, distance: CGFloat)) {
        core.highlight.style(through: place.index)
        textView.layoutIfNeeded()
        // The layout is lazy: bringing the place into view lays out the lines around it before it is measured.
        textView.scrollRangeToVisible(NSRange(location: place.index, length: 0))
        textView.layoutIfNeeded()
        guard let rect = caretRect(at: place.index) else { return }
        let top = -textView.adjustedContentInset.top
        let end = textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom
        let y = min(max(rect.minY - place.distance, top), max(top, end))
        textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: y), animated: false)
    }

    private func caretRect(at index: Int) -> CGRect? {
        textView.position(from: textView.beginningOfDocument, offset: index).map { textView.caretRect(for: $0) }
    }

    private func applyStyle() {
        let style = core.style
        // Setting the font of a text view sets it on all the text and so wipes the fonts of headings and
        // emphasis; the restyle of the highlighting has put the base font on the text already. Only an empty
        // view needs it (for the first characters typed).
        if textView.textStorage.length == 0 { textView.font = style.baseFont }
        textView.backgroundColor = style.backgroundColor
        textView.overrideUserInterfaceStyle = style.appearance == .dark ? .dark : .light
        textView.tintColor = style.cursorColor
        textView.typingAttributes = style.baseAttributes
        accessoryBar.apply(style: style)
        textView.setNeedsLayout()
    }

    // MARK: Bar above the keyboard

    /// The bar is for the software keyboard; with a hardware keyboard it would float over the text.
    private func updateAccessoryBar() {
        let wanted: UIView? = HardwareKeyboard.isConnected ? nil : accessoryBar
        guard textView.inputAccessoryView !== wanted else { return }
        textView.inputAccessoryView = wanted
        if textView.isFirstResponder { textView.reloadInputViews() }
        refreshBar()
    }

    /// Greys out the buttons that would do nothing at the selection: those whose command makes no edit and that
    /// have no text of their own to type instead.
    private func undoStateChanged(in sender: ObjectIdentifier?) {
        // Only the undo manager of this editor.
        guard let manager = textView.undoManager, sender == ObjectIdentifier(manager) else { return }
        refreshBar()
    }

    private func refreshBar() {
        let manager = textView.undoManager
        var unavailable: Set<AccessoryAction> = []
        for action in AccessoryAction.allCases where action.fallbackText == nil {
            guard let command = action.command else { continue }
            if !textView.isEditable || !core.isAvailable(command, selection: textView.selectedRange) {
                unavailable.insert(action)
            }
        }
        accessoryBar.update(
            canUndo: manager?.canUndo ?? false, canRedo: manager?.canRedo ?? false, unavailable: unavailable)
        accessoryBar.showPickDate(typedDateRequest() != nil)
    }

    /// A button of the bar. The edits are the commands of the shortcuts; undo, redo and the keyboard are the
    /// text view's own.
    func perform(_ action: AccessoryAction) {
        switch action {
        case .undo: textView.undoManager?.undo()
        case .redo: textView.undoManager?.redo()
        case .dismissKeyboard: textView.resignFirstResponder()
        default:
            guard let command = action.command else { break }
            // A command with no edit here (`#` in code) types its text, as the key would.
            if !run(command), let text = action.fallbackText, textView.isEditable, textView.markedTextRange == nil {
                isApplying = true
                textView.insertText(text)
                isApplying = false
            }
        }
        refreshBar()
    }

    // MARK: Editing

    private func setSelection(_ range: NSRange) { textView.selectedRange = range }

    /// Applies an edit like a user edit (through the text input, so it is undoable).
    func apply(_ edit: TextEdit, keeping selection: NSRange? = nil) {
        // A key that only moves the selection changes no text: no edit, nothing unsaved.
        if edit.range.length == 0 && edit.replacement.isEmpty {
            setSelection(edit.selection)
            return
        }
        isApplying = true
        defer { isApplying = false }
        let before = changeCount
        if let range = textRange(for: edit.range) { textView.replace(range, withText: edit.replacement) }
        // The text input may or may not call the delegate for this; the session must hear about it once.
        if changeCount == before { core.session.userDidEdit() }
        if let selection {
            let start = edit.map(selection.location)
            textView.selectedRange = NSRange(
                location: start, length: max(0, edit.map(selection.location + selection.length) - start))
        } else {
            textView.selectedRange = edit.selection
        }
    }

    private func textRange(for range: NSRange) -> UITextRange? {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
            let end = textView.position(from: start, offset: range.length)
        else { return nil }
        return textView.textRange(from: start, to: end)
    }

    private func run(_ command: EditorCommand, selection: NSRange? = nil) -> Bool {
        guard textView.markedTextRange == nil, textView.isEditable else { return false }
        guard let edit = core.edit(for: command, selection: selection ?? textView.selectedRange) else { return false }
        apply(edit)
        return true
    }

    /// Whether the shortcut would change anything at the selection (nothing is applied).
    private func canHandle(_ chord: KeyChord) -> Bool {
        guard textView.markedTextRange == nil, textView.isEditable,
            let command = EditorKeyMap.command(for: chord)
        else { return false }
        return core.edit(for: command, selection: textView.selectedRange) != nil
    }

    private func handle(_ chord: KeyChord) -> Bool {
        guard let command = EditorKeyMap.command(for: chord) else { return false }
        return run(command)
    }

    /// The character index under `point` (in the coordinates of the text view), from the layout fragments.
    /// `closestPosition(to:)` is not used: with this layout it returned the end of the document (ADR 0001).
    func hitIndex(at point: CGPoint) -> Int? {
        guard let manager = textView.textLayoutManager else { return nil }
        let inset = textView.textContainerInset
        let local = CGPoint(x: point.x - inset.left, y: point.y - inset.top)
        guard let fragment = manager.textLayoutFragment(for: local),
            let start = fragment.textElement?.elementRange?.location
        else { return nil }
        let base = manager.offset(from: manager.documentRange.location, to: start)
        let inFragment = CGPoint(
            x: local.x - fragment.layoutFragmentFrame.minX, y: local.y - fragment.layoutFragmentFrame.minY)
        for line in fragment.textLineFragments where line.typographicBounds.contains(inFragment) {
            let inLine = CGPoint(
                x: inFragment.x - line.typographicBounds.minX, y: inFragment.y - line.typographicBounds.minY)
            return base + line.characterIndex(for: inLine)
        }
        return nil
    }

    // MARK: UIGestureRecognizerDelegate

    /// The tap on a date goes along with the taps of the text view (the caret still moves there).
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool { true }

    // MARK: UITextViewDelegate

    func textViewDidChangeSelection(_ textView: UITextView) {
        refreshBar()
        core.selectionDidChange(to: textView.selectedRange) { [weak self] line in
            guard let self, let manager = self.textView.textLayoutManager,
                let content = manager.textContentManager,
                let start = content.location(content.documentRange.location, offsetBy: line.location),
                let end = content.location(start, offsetBy: line.length),
                let range = NSTextRange(location: start, end: end)
            else { return }
            manager.invalidateLayout(for: range)
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        changeCount += 1
        refreshBar()
        if !isProgrammatic {
            core.session.userDidEdit(undoing: textView.undoManager.map { $0.isUndoing || $0.isRedoing } ?? false)
        }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !isApplying, !isProgrammatic, textView.markedTextRange == nil else { return true }
        if text == "\n" { return !run(.newline, selection: range) }
        // Backspace at the caret; a selected character that is deleted is an ordinary replacement.
        if text.isEmpty, range.length == 1, textView.selectedRange.length == 0 {
            // Backspace: the caret is after the deleted character.
            return !run(.deleteBackward, selection: NSRange(location: range.location + 1, length: 0))
        }
        guard text.count == 1, EditorCommands.isPairCharacter(text) else { return true }
        return !run(.typed(text), selection: range)
    }

    // MARK: EditorBuffer

    func applyUserEdit(_ edit: TextEdit) {
        apply(edit, keeping: textView.selectedRange)
    }

    var text: String { textView.text }

    func replace(_ range: NSRange, with replacement: String) {
        let selection = textView.selectedRange
        isProgrammatic = true
        textView.textStorage.replaceCharacters(in: range, with: replacement)
        isProgrammatic = false
        textView.undoManager?.removeAllActions()
        let diff = TextDiff(range: range, replacement: replacement)
        let start = diff.map(selection.location)
        textView.selectedRange = NSRange(
            location: start, length: max(0, diff.map(selection.location + selection.length) - start))
    }

    func load(_ text: String) {
        isProgrammatic = true
        core.highlight.load(text)
        isProgrammatic = false
        textView.undoManager?.removeAllActions()
        textView.selectedRange = NSRange(location: 0, length: 0)
    }

    func reveal(_ range: NSRange) {
        textView.selectedRange = range
        textView.scrollRangeToVisible(range)
    }
}

/// The editor as a SwiftUI view (iOS). `session` says what is shown and learns what changes; the app saves
/// when the session asks for it.
public struct EditorView: UIViewRepresentable {
    public let session: EditorSession
    public var configuration: EditorConfiguration

    @Environment(\.colorScheme) private var colorScheme

    public init(session: EditorSession, configuration: EditorConfiguration = EditorConfiguration()) {
        self.session = session
        self.configuration = configuration
    }

    /// The surface of the note can differ from the window (`EditorConfiguration.appearance`).
    private var resolvedAppearance: Appearance { configuration.appearance ?? (colorScheme == .dark ? .dark : .light) }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> UITextView {
        let controller = EditorController(
            session: session, configuration: configuration, appearance: resolvedAppearance)
        context.coordinator.controller = controller
        controller.textView.isEditable = configuration.isEditable
        return controller.textView
    }

    public func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.controller?.use(session)
        context.coordinator.controller?.update(
            configuration: configuration, appearance: resolvedAppearance)
    }

    public static func dismantleUIView(_ view: UITextView, coordinator: Coordinator) {
        if let controller = coordinator.controller { controller.core.session.detach(controller) }
    }

    @MainActor
    public final class Coordinator {
        var controller: EditorController?
    }
}
#endif
