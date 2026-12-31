import SharedUI
import SwiftUI
import ThemeKit

/// The divider between a side panel and the note (docs/09): a line with a wider grab area, which is there also when the
/// theme draws no line. Dragging changes the width of the panel within `range`, a double click restores
/// `defaultWidth`, VoiceOver can adjust it in steps.
struct PanelDivider: View {
    /// Where the panel is: a panel on the leading side grows when the divider moves right.
    enum Side {
        case leading
        case trailing
    }

    @Binding var width: Double
    let side: Side
    let range: ClosedRange<Double>
    let defaultWidth: Double
    let label: LocalizedStringKey
    @Environment(\.chrome) private var chrome
    @State private var widthAtStart: Double?

    var body: some View {
        WindowLine(.vertical, palette: chrome)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = widthAtStart ?? clamped(width)
                                widthAtStart = start
                                let delta = Double(value.translation.width) * (side == .leading ? 1 : -1)
                                width = clamped(start + delta)
                            }
                            .onEnded { _ in widthAtStart = nil }
                    )
                    .onTapGesture(count: 2) { width = defaultWidth }
                    .accessibilityElement()
                    .accessibilityLabel(Text(label))
                    .accessibilityValue(Text(verbatim: "\(Int(clamped(width))) pt"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: width = clamped(width + 16)
                        case .decrement: width = clamped(width - 16)
                        @unknown default: break
                        }
                    }
            }
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

/// The widths of the side panels, remembered for the whole app (the settings of the app, not of one window).
enum PanelWidth {
    static let sidebarDefault = 240.0
    static let sidebarRange = 200.0...420.0
    static let agentDefault = 340.0
    static let agentRange = 240.0...480.0
}
