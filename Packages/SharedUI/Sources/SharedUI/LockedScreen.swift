#if canImport(AppKit)
import IconKit
import SwiftUI

/// What the Mac shows in place of a locked note or a closed journal, so that both look the same: the lock, the name,
/// why nothing is shown, and the panel that unlocks it.
public struct LockedScreen<Panel: View>: View {
    private let title: Text
    private let message: Text
    private let panel: Panel

    public init(title: Text, message: Text, @ViewBuilder panel: () -> Panel) {
        self.title = title
        self.message = message
        self.panel = panel()
    }

    public var body: some View {
        VStack(spacing: 14) {
            AppIconView(.lock, size: 48.5)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            // Only the texts are centered: the fields of the panel start at the left.
            title.font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            message.foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            panel
        }
        .padding(32)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
