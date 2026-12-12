import CoreGraphics

/// Measures shared by every kind of content in the middle column (docs/09), so that the top edge of the text is
/// the same in the editor, the preview, the task views, the Kanban and the calendar.
public enum ContentMetrics {
    /// The gap between the top of the content area and the first line (points). The preview page gets it as the
    /// CSS variable `--n62-content-top`.
    public static let topInset: CGFloat = 28
}

/// The size of the text, one setting for the editor and the preview (docs/09). The size is that of the editor font in
/// points; the line height, the side margin and the size of the preview text follow from it by fixed ratios, so the
/// two look equally large.
public enum TextSize {
    public static let range: ClosedRange<Double> = 11...20
    public static let `default`: Double = 13

    /// `size` limited to the range (an unusable stored value gives the default).
    public static func clamped(_ size: Double) -> Double {
        size.isFinite ? min(max(size.rounded(), range.lowerBound), range.upperBound) : `default`
    }

    /// The height of a line of the editor (the design has 23 pt at 13 pt).
    public static func lineHeight(for size: Double) -> CGFloat { CGFloat((clamped(size) * 1.8).rounded()) }

    /// The margin at the sides of the editor text (the design has 48 pt at 13 pt).
    public static func horizontalMargin(for size: Double) -> CGFloat { CGFloat((clamped(size) * 48 / 13).rounded()) }

    /// The size of the preview text in CSS pixels (15 at 13 pt): the sans-serif face of the preview looks smaller
    /// than the monospaced one of the editor at the same size.
    public static func previewPixels(for size: Double) -> CGFloat { CGFloat((clamped(size) * 15 / 13).rounded()) }
}
