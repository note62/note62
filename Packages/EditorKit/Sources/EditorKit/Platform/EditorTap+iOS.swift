#if canImport(UIKit) && !canImport(AppKit)
import UIKit

// A tap on the checkbox of a task (docs/03, "Klepnutí na iOS"). The rules are `TaskTap`; this knows the glyphs.

extension EditorController {
    /// The checkbox tap has its own recognizer; while the finger is on a checkbox the recognizers of the text view
    /// do not begin, so the caret and the keyboard stay where they are.
    func installCheckboxTap() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedCheckbox(_:)))
        tap.delegate = self
        textView.checkboxTap = tap
        textView.isOnCheckbox = { [weak self] point in self?.checkbox(at: point) != nil }
        textView.addGestureRecognizer(tap)
        textView.taskActions = { [weak self] in
            (self?.taskAccessibilityActions() ?? []) + (self?.linkAccessibilityActions() ?? [])
                + (self?.tagAccessibilityActions() ?? [])
        }
    }

    @objc private func tappedCheckbox(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let box = checkbox(at: gesture.location(in: textView)) else { return }
        toggleTask(box: box)
    }

    /// The `[` of the checkbox whose finger target has `point` (in the coordinates of the text view).
    private func checkbox(at point: CGPoint) -> Int? {
        guard textView.isEditable, textView.markedTextRange == nil, let manager = textView.textLayoutManager else {
            return nil
        }
        let inset = textView.textContainerInset
        let local = CGPoint(x: point.x - inset.left, y: point.y - inset.top)
        // The margin left of the text belongs to the line beside it.
        let probe = CGPoint(x: textView.textContainer.lineFragmentPadding + 1, y: local.y)
        guard let fragment = manager.textLayoutFragment(for: probe),
            let start = fragment.textElement?.elementRange?.location,
            let line = fragment.textLineFragments.first
        else { return nil }
        let base = manager.offset(from: manager.documentRange.location, to: start)
        let lineBounds = line.typographicBounds.offsetBy(
            dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY)
        guard local.y >= lineBounds.minY, local.y < lineBounds.maxY else { return nil }
        let text = textView.textStorage.string as NSString
        guard let box = taskBox(at: base, in: text) else { return nil }
        let x = { (offset: Int) in lineBounds.minX + line.locationForCharacter(at: offset - base).x }
        let (open, close) = (x(box), x(box + 3))
        let width = abs(close - open)
        let glyphs = CGRect(x: min(open, close), y: lineBounds.minY, width: width, height: lineBounds.height)
        let target = TaskTap.target(checkbox: glyphs, textStartX: x(TaskTap.textStart(in: text, box: box)))
        return target.contains(local) ? box : nil
    }

    private func taskBox(at location: Int, in text: NSString) -> Int? {
        TaskTap.checkbox(
            in: text, at: location, isEditable: textView.isEditable,
            isPlainText: core.configuration.isPlainText,
            tokens: { range in
                // Finishes the pending tokenization of a long note first.
                _ = core.highlight.lineKind(at: range.lowerBound)
                return core.highlight.syntax.tokens(in: range)
            })
    }

    /// The same as the command that toggles a task, as one step of undo; the caret, the keyboard and the scrolling
    /// stay.
    private func toggleTask(box: Int) {
        let text = textView.textStorage.string as NSString
        let edit = TaskTap.edit(box: box, in: text, selection: textView.selectedRange) {
            core.edit(for: .toggleTask, selection: $0)
        }
        guard let edit else { return }
        hideCompletion()
        let offset = textView.contentOffset
        apply(edit)
        textView.setContentOffset(offset, animated: false)
    }

    /// The link at the caret, for VoiceOver.
    private func linkAccessibilityActions() -> [UIAccessibilityCustomAction] {
        guard let link = selectedLink() else { return [] }
        let name = String(localized: "link.open", bundle: .module)
        return [
            UIAccessibilityCustomAction(name: name) { [weak self] _ in self?.core.session.open(link) ?? false }
        ]
    }

    /// The tag at the caret, for VoiceOver.
    private func tagAccessibilityActions() -> [UIAccessibilityCustomAction] {
        guard let tag = selectedTag() else { return [] }
        let name = String(localized: "tag.show", bundle: .module)
        return [
            UIAccessibilityCustomAction(name: name) { [weak self] _ in
                self?.core.session.open(tag)
                return true
            }
        ]
    }

    /// VoiceOver reads the note as one element: its action toggles the task on the line of the caret.
    private func taskAccessibilityActions() -> [UIAccessibilityCustomAction] {
        let text = textView.textStorage.string as NSString
        guard textView.markedTextRange == nil,
            let box = taskBox(at: textView.selectedRange.location, in: text)
        else { return [] }
        let name = String(localized: "shortcut.toggleTask", bundle: .module)
        return [
            UIAccessibilityCustomAction(name: name) { [weak self] _ in
                self?.toggleTask(box: box)
                return true
            }
        ]
    }
}

extension EditorController {
    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Asked when the touch begins, so before any recognizer of the text view would begin.
        textView.isPencilTouch = touch.type == .pencil
        let isOwnTap = gestureRecognizer === textView.checkboxTap || gestureRecognizer === textView.linkTap
        if isOwnTap, textView.isPencilTouch { return false }
        return !textView.isOnSuggestions(touch.location(in: textView))
    }

    /// The tap on a date goes along with the taps of the text view (the caret still moves there).
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool { true }
}
#endif
