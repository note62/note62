import Foundation

extension EditorSession {
    /// The (fractional) 0-based source line at the top of the editor now.
    public func topLine() -> Double { buffer?.topLine() ?? 0 }

    /// Scrolls the editor so that this (fractional) source line is at the top; the caret stays and the scroll is
    /// not reported through `onScroll`.
    public func scroll(toTopLine line: Double) { buffer?.scroll(toTopLine: line) }
}
