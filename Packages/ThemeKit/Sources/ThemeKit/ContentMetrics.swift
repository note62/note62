import CoreGraphics

/// Measures shared by every kind of content in the middle column (docs/09), so that the top edge of the text is
/// the same in the editor, the preview, the task views, the Kanban and the calendar.
public enum ContentMetrics {
    /// The gap between the top of the content area and the first line (points). The preview page gets it as the
    /// CSS variable `--n62-content-top`.
    public static let topInset: CGFloat = 28
}
