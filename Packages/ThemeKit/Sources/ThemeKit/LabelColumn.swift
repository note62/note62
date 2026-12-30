#if canImport(AppKit)
import AppKit

/// The column of the labels of a form (#1566): as wide as its longest label, so that none is cut in any language.
public enum LabelColumn {
    /// `least` is the width the form has when the labels fit into it, `most` what leaves room for its controls.
    public static func width(
        of labels: [String], size: CGFloat, weight: NSFont.Weight = .regular, least: CGFloat, most: CGFloat
    ) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let widest = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        guard widest > least else { return least }
        return min(widest.rounded(.up) + 1, most)
    }
}
#endif
