import SharedUI
import SwiftUI
import UIKit

// The way back after a rename or a move: the bar (as on the Mac), and ⌘Z and the undo gestures of the system while
// no text has the focus (docs/09).

/// What the last rename or move did, with the way back.
struct RefactorUndoBar: View {
    let session: VaultSession
    let fail: (String) -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        if let outcome = session.lastRefactor, session.showsRefactorBar {
            let message =
                session.earlierRefactors.isEmpty
                ? RefactorText.done(outcome) : BulkText.moved(session.earlierRefactors.count + 1)
            HStack(spacing: 8) {
                AppIconView(.checkCircle).foregroundStyle(palette.muted)
                Text(verbatim: message)
                    .foregroundStyle(palette.text)
                    .lineLimitForTextSize()
                    .holdsUndoBarUnderVoiceOver(session, part: 0)
                Spacer(minLength: 8)
                ActionButton(title: "Undo") {
                    Task { if let failure = await session.undoLatest() { fail(failure) } }
                }
                .disabled(!session.canUndoLatest)
                .holdsUndoBarUnderVoiceOver(session, part: 1)
                Button {
                    session.dismissLastRefactor()
                } label: {
                    AppIconView(.close)
                        .foregroundStyle(palette.muted)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Dismiss"))
                .holdsUndoBarUnderVoiceOver(session, part: 2)
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            .background(palette.chrome, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .holdsUndoBarUnderPointer(session)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: message) { AccessibilityNotification.Announcement(message).post() }
        }
    }
}

/// Gives the system an undo manager with the latest change of the lists. It is the first responder only while no text
/// has the focus, so that in the editor ⌘Z and the gestures stay with the text.
struct ListUndoResponder: View {
    let session: VaultSession
    let fail: (String) -> Void

    /// Counts the attempts: the system forgets the action once it is used, so what stays on offer is registered again.
    @State private var attempts = 0

    var body: some View {
        UndoHost(offer: offer, attempts: attempts) {
            Task {
                if let failure = await session.undoLatest() { fail(failure) }
                attempts += 1
            }
        }
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private var offer: UndoOffer? {
        switch session.latestUndo {
        case .trash: session.lastTrashed.map(UndoOffer.trash)
        case .refactor: session.lastRefactor.map(UndoOffer.refactor)
        case nil: nil
        }
    }
}

private enum UndoOffer: Equatable {
    case trash(TrashedItem)
    case refactor(RefactorOutcome)
}

private struct UndoHost: UIViewRepresentable {
    let offer: UndoOffer?
    let attempts: Int
    let undo: () -> Void

    func makeUIView(context: Context) -> UndoResponderView { UndoResponderView() }

    func updateUIView(_ view: UndoResponderView, context: Context) {
        view.undo = undo
        view.show(offer, attempts: attempts)
    }
}

private final class UndoResponderView: UIView {
    var undo: () -> Void = {}
    private var offer: UndoOffer?
    private var attempts = 0
    private let manager = UndoManager()

    override var undoManager: UndoManager? { manager }
    override var canBecomeFirstResponder: Bool { offer != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for name in [UITextView.textDidEndEditingNotification, UITextField.textDidEndEditingNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(textEnded), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ new: UndoOffer?, attempts: Int) {
        guard new != offer || attempts != self.attempts else { return }
        offer = new
        self.attempts = attempts
        manager.removeAllActions()
        guard new != nil else {
            if isFirstResponder { resignFirstResponder() }
            return
        }
        manager.registerUndo(withTarget: self) { view in
            MainActor.assumeIsolated { view.undo() }
        }
        claim()
    }

    @objc private func textEnded() { claim() }

    /// Takes the focus once the dialog that made the change is gone, unless a text has it.
    private func claim() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, offer != nil, let window, !Self.hasTextFocus(window) else { return }
            becomeFirstResponder()
        }
    }

    private static func hasTextFocus(_ view: UIView) -> Bool {
        if view.isFirstResponder, view is UITextInput { return true }
        return view.subviews.contains { hasTextFocus($0) }
    }
}
