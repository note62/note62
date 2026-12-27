import Foundation

/// What the preview reports to the app. Every method is optional (empty by default).
@MainActor
public protocol PreviewControllerDelegate: AnyObject {
    /// A task circle was clicked. The host edits the line (TasksKit) and shows the new text; the preview then updates.
    func preview(_ preview: PreviewController, toggleTaskAtLine line: Int)
    /// A circle in a ```` ```tasks ```` block was clicked. The task is on `line` (0-based) of the note `path`; `source`
    /// is the line as the view saw it, so the host can refuse a change made on stale data.
    func preview(_ preview: PreviewController, toggleTaskInNote path: String, line: Int, source: String)
    /// The button of a ```` ```view ```` block was clicked. `key` is the key of the block in
    /// ``PreviewEnvironment/viewBlocks`` (the text of the block, `PreviewTaskView.key(forBlock:)`).
    func preview(_ preview: PreviewController, openViewBlock key: String)
    /// A link to a note or an attachment was clicked. `path` is what the host's link map resolved, nil when it did not.
    func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String)
    /// The source link of a task in a ```` ```tasks ```` block was clicked: show the note `path` at `line` (0-based).
    func preview(_ preview: PreviewController, openNote path: String, atLine line: Int)
    /// A web or mail link was clicked (only `http`, `https` and `mailto` ever arrive here).
    func preview(_ preview: PreviewController, openURL url: URL)
    /// A tag of the text was clicked; `name` is without `#`.
    func preview(_ preview: PreviewController, openTag name: String)
    /// A picture of the vault was tapped (not one inside a link).
    func preview(_ preview: PreviewController, openImage path: String, occurrence: Int?)
    /// The editor should jump to this line (the menu "Edit Note" off a selection).
    func preview(_ preview: PreviewController, editLine line: Int)
    /// The reader ⌥-clicked: the editor should jump to this spot.
    func preview(_ preview: PreviewController, editAt point: PreviewEditPoint)
    /// The editor should select the source of the selection: these lines (0-based, inclusive).
    func preview(_ preview: PreviewController, editLines lines: ClosedRange<Int>)
    /// The user scrolled the preview; `line` is the (fractional) source line at the top.
    func preview(_ preview: PreviewController, didScrollToLine line: Double)
    /// The reader chose a state of a task in the context menu. The host writes it like a click on the circle does
    /// (one edit of the user, which can be undone); the preview then updates.
    func preview(_ preview: PreviewController, setTask state: PreviewTaskState, of task: PreviewTaskTarget)
    /// The menu opens over a task: what it has now (to check the current choices); nil offers the states only.
    func preview(_ preview: PreviewController, detailsOf task: PreviewTaskTarget) -> PreviewTaskDetails?
    /// The reader chose a priority, repeat or due date in the menu; the host writes it like a state.
    func preview(_ preview: PreviewController, change: PreviewTaskChange, of task: PreviewTaskTarget)
    /// The reader chose "Custom…" of the repeat, or the repeat written by hand, in the menu (Mac): the host opens the
    /// recurrence editor at `point` of the web view (`PreviewController.webView`).
    func preview(_ preview: PreviewController, editRecurrenceOf task: PreviewTaskTarget, at point: CGPoint)
}

extension PreviewControllerDelegate {
    public func preview(_ preview: PreviewController, toggleTaskAtLine line: Int) {}
    public func preview(_ preview: PreviewController, toggleTaskInNote path: String, line: Int, source: String) {}
    public func preview(_ preview: PreviewController, openViewBlock key: String) {}
    public func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String) {}
    public func preview(_ preview: PreviewController, openNote path: String, atLine line: Int) {}
    public func preview(_ preview: PreviewController, openURL url: URL) {}
    public func preview(_ preview: PreviewController, openTag name: String) {}
    public func preview(_ preview: PreviewController, openImage path: String, occurrence: Int?) {}
    public func preview(_ preview: PreviewController, editLine line: Int) {}
    public func preview(_ preview: PreviewController, editAt point: PreviewEditPoint) {
        self.preview(preview, editLine: point.line)
    }
    public func preview(_ preview: PreviewController, editLines lines: ClosedRange<Int>) {
        self.preview(preview, editLine: lines.lowerBound)
    }
    public func preview(_ preview: PreviewController, didScrollToLine line: Double) {}
    public func preview(_ preview: PreviewController, setTask state: PreviewTaskState, of task: PreviewTaskTarget) {}
}
