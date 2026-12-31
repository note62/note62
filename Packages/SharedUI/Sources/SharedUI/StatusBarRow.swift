#if canImport(AppKit)
import SwiftUI

/// A row of the status bar that lets whole items leave until the rest fits (docs/09): nothing is cut. `content` draws
/// the row for a step. Its views exist once per step, so a view with a state or a popover of its own belongs outside.
public struct StatusBarRow<Content: View>: View {
    private let steps: [StatusBarFit]
    private let content: (StatusBarFit) -> Content

    public init(items: [StatusBarItem], @ViewBuilder content: @escaping (StatusBarFit) -> Content) {
        steps = StatusBarFit.steps(for: items)
        self.content = content
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(steps, id: \.self) { content($0) }
        }
    }
}
#endif
