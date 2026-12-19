import CoreGraphics

/// How a row of a task list shares its width between the text of the task and the link to its note (#877). The text
/// takes everything the link does not need; when both do not fit, the folder of the link is cut first (down to its
/// minimum, the icon and the name of the note), and only then the text.
public enum TaskRowWidths {
    /// The widths of the text and the link for `available` width (the row without the fixed parts).
    public static func widths(
        available: CGFloat, textIdeal: CGFloat, linkIdeal: CGFloat, linkMinimum: CGFloat
    ) -> (text: CGFloat, link: CGFloat) {
        let available = max(0, available)
        let floor = min(linkMinimum, linkIdeal)
        let link = max(floor, min(linkIdeal, available - textIdeal))
        return (max(0, available - link), link)
    }
}
