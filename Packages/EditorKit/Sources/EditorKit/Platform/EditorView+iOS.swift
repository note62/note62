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
        UIKeyCommand.inputUpArrow: "up", UIKeyCommand.inputDownArrow: "down", "\t": "tab", "\r": "return",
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
            case "tab": input = "\t"
            case "return": input = "\r"
            default: input = binding.chord.key
            }
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(handleShortcut(_:)))
            command.wantsPriorityOverSystemBehavior = true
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
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        textView.addGestureRecognizer(tap)
        applyStyle()
        session.attach(self)
    }

    /// SwiftUI may give the same view another session.
    func use(_ session: EditorSession) {
        core.rebind(to: session, buffer: self)
    }

    func update(configuration: EditorConfiguration, appearance: Appearance) {
        if core.update(configuration: configuration, appearance: appearance) { applyStyle() }
        textView.isEditable = configuration.isEditable
    }

    private func applyStyle() {
        let style = core.style
        // Setting the font of a text view sets it on all the text and so wipes the fonts of headings and
        // emphasis; the restyle of the highlighting has put the base font on the text already. Only an empty
        // view needs it (for the first characters typed).
        if textView.textStorage.length == 0 { textView.font = style.baseFont }
        textView.backgroundColor = style.backgroundColor
        textView.tintColor = style.cursorColor
        textView.typingAttributes = style.baseAttributes
        textView.setNeedsLayout()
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

    /// The selection before the touch: the tap of the text view moves the caret, a tap on a task circle must not.
    private var selectionBeforeTouch = NSRange(location: 0, length: 0)

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard textView.isEditable, gesture.state == .ended, let index = hitIndex(at: gesture.location(in: textView)),
            let box = core.checkboxStart(near: index), let edit = core.taskToggleEdit(boxStart: box)
        else { return }
        apply(edit, keeping: selectionBeforeTouch)
        let kept = textView.selectedRange
        // The tap of the text view itself comes later and moves the caret; put it back.
        Task { @MainActor [weak self] in self?.textView.selectedRange = kept }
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

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        selectionBeforeTouch = textView.selectedRange
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    // MARK: UITextViewDelegate

    func textViewDidChangeSelection(_ textView: UITextView) {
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
        if !isProgrammatic { core.session.userDidEdit() }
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

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> UITextView {
        let controller = EditorController(
            session: session, configuration: configuration, appearance: colorScheme == .dark ? .dark : .light)
        context.coordinator.controller = controller
        controller.textView.isEditable = configuration.isEditable
        return controller.textView
    }

    public func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.controller?.use(session)
        context.coordinator.controller?.update(
            configuration: configuration, appearance: colorScheme == .dark ? .dark : .light)
    }

    public static func dismantleUIView(_ view: UITextView, coordinator: Coordinator) {
        coordinator.controller?.core.session.detach()
    }

    @MainActor
    public final class Coordinator {
        var controller: EditorController?
    }
}
#endif
