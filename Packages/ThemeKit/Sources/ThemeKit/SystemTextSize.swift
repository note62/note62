#if canImport(SwiftUI)
import SwiftUI

/// The size of the text of a note on iPhone and iPad: it follows the text size of the system (Dynamic Type,
/// docs/09). There is no own setting. The result goes the same way as the text size of the Mac (`TextSize`): the
/// editor font in points and the preview text in CSS pixels.
public enum SystemTextSize {
    /// The editor and the preview at the default size of the system (Large).
    static let editorBase: CGFloat = 16
    static let previewBase: CGFloat = 15

    public static func editorPoints(for size: DynamicTypeSize) -> CGFloat { scaled(editorBase, for: size) }

    public static func previewPixels(for size: DynamicTypeSize) -> CGFloat { scaled(previewBase, for: size) }

    /// `base` grown in the proportion of the body text of the system.
    private static func scaled(_ base: CGFloat, for size: DynamicTypeSize) -> CGFloat {
        (base * bodyPoints(for: size) / bodyPoints(for: .large)).rounded()
    }

    /// The size of the body text at each size of the system (Human Interface Guidelines, "Typography").
    private static func bodyPoints(for size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xSmall: 14
        case .small: 15
        case .medium: 16
        case .large: 17
        case .xLarge: 19
        case .xxLarge: 21
        case .xxxLarge: 23
        case .accessibility1: 28
        case .accessibility2: 33
        case .accessibility3: 40
        case .accessibility4: 47
        case .accessibility5: 53
        @unknown default: 17
        }
    }
}
#endif
