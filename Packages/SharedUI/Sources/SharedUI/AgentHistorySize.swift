import CoreGraphics
import Foundation

/// The size of the conversation history popover of the agent panel (#911): the default, the limits and the size the
/// person dragged it to. The popover itself cannot be resized by the system, so the app draws a grip and calls these.
public enum AgentHistorySize {
    public static let minWidth: CGFloat = 320
    public static let maxWidth: CGFloat = 900
    public static let minHeight: CGFloat = 240
    public static let maxHeight: CGFloat = 900
    public static let defaultWidth: CGFloat = 460
    /// Fits about ten rows (38 pt each) and the header without scrolling.
    public static let defaultHeight: CGFloat = 460
    /// What the popover leaves of the app window: the header of the panel and the margin around the popover.
    public static let windowMargin: CGFloat = 80

    public static let defaultSize = CGSize(width: defaultWidth, height: defaultHeight)

    /// `size` held between the limits; on a small window the maximum drops to the window (never below the minimum).
    public static func clamped(_ size: CGSize, windowSize: CGSize? = nil) -> CGSize {
        guard size.width.isFinite, size.height.isFinite else { return clamped(defaultSize, windowSize: windowSize) }
        let maxW = windowSize.map { min(maxWidth, max(minWidth, $0.width - windowMargin)) } ?? maxWidth
        let maxH = windowSize.map { min(maxHeight, max(minHeight, $0.height - windowMargin)) } ?? maxHeight
        return CGSize(
            width: min(max(size.width, minWidth), maxW),
            height: min(max(size.height, minHeight), maxH))
    }

    /// The size dragged by `translation` from `start`.
    public static func resized(from start: CGSize, translation: CGSize, windowSize: CGSize? = nil) -> CGSize {
        clamped(
            CGSize(width: start.width + translation.width, height: start.height + translation.height),
            windowSize: windowSize)
    }
}

/// The remembered size, global for the app (not per vault).
public struct AgentHistorySizeStore: @unchecked Sendable {
    private let defaults: UserDefaults
    static let widthKey = "agentHistoryWidth"
    static let heightKey = "agentHistoryHeight"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// The saved size held between the limits, or the default when nothing (or nothing usable) is saved.
    public func load(windowSize: CGSize? = nil) -> CGSize {
        let width = defaults.double(forKey: Self.widthKey)
        let height = defaults.double(forKey: Self.heightKey)
        guard width > 0, height > 0 else {
            return AgentHistorySize.clamped(AgentHistorySize.defaultSize, windowSize: windowSize)
        }
        return AgentHistorySize.clamped(CGSize(width: width, height: height), windowSize: windowSize)
    }

    public func save(_ size: CGSize) {
        let size = AgentHistorySize.clamped(size)
        defaults.set(Double(size.width), forKey: Self.widthKey)
        defaults.set(Double(size.height), forKey: Self.heightKey)
    }
}
