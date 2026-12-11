#if canImport(AppKit)
import AppKit
import Observation
import SwiftUI

/// The state of the list of suggestions under the caret.
@MainActor
@Observable
final class CompletionPopupModel {
    var suggestions: [LinkSuggestion] = []
    var selected = 0
    @ObservationIgnored var onAccept: (Int) -> Void = { _ in }

    func move(by offset: Int) {
        guard !suggestions.isEmpty else { return }
        selected = (selected + offset + suggestions.count) % suggestions.count
    }
}

private struct CompletionList: View {
    let model: CompletionPopupModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                        row(suggestion, isSelected: index == model.selected)
                            .id(index)
                            .onTapGesture { model.onAccept(index) }
                    }
                }
                .padding(4)
            }
            .onChange(of: model.selected) { proxy.scrollTo(model.selected) }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
        .accessibilityElement(children: .contain)
    }

    private func row(_ suggestion: LinkSuggestion, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: Self.symbol(for: suggestion.kind))
                .frame(width: 16)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .accessibilityHidden(true)
            Text(suggestion.title)
                .lineLimit(1)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
            Spacer(minLength: 8)
            if let detail = suggestion.detail {
                Text(detail)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .background(isSelected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func symbol(for kind: LinkSuggestion.Kind) -> String {
        switch kind {
        case .note: "doc.text"
        case .attachment: "paperclip"
        case .heading: "number"
        case .block: "text.quote"
        case .create: "plus.circle"
        case .recurrence: "arrow.triangle.2.circlepath"
        case .tag: "number.square"
        }
    }
}

/// The list of suggestions, a subview of the text view that sits under the caret.
@MainActor
final class CompletionPopupView: NSView {
    let model = CompletionPopupModel()
    private let host: NSHostingView<CompletionList>
    static let rowHeight: CGFloat = 24
    static let visibleRows = 8

    override init(frame: NSRect) {
        host = NSHostingView(rootView: CompletionList(model: model))
        super.init(frame: frame)
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var height: CGFloat {
        CGFloat(min(model.suggestions.count, Self.visibleRows)) * Self.rowHeight + 8
    }
}
#endif
