import AppKit
import IconKit
import IconKitUI
import SharedUI
import SwiftUI
import ThemeKit

/// The floating windows of the main window that start with a text field: quick open, vault search and the
/// command palette.
enum WindowOverlay: String, Identifiable {
    case quickOpen
    case search
    case commands

    var id: String { rawValue }
}

extension FocusedValues {
    @Entry var overlay: Binding<WindowOverlay?>?
}

/// Layout shared by the three: a search field on top, the list below it and a line of hints at the bottom, in
/// a rounded panel over the window (like Spotlight or Open Quickly in Xcode). Arrow keys move the selection of
/// the model, Return runs it and Escape closes the panel.
struct PalettePanel<Content: View, Footer: View>: View {
    @Environment(\.chrome) private var frame
    let prompt: LocalizedStringKey
    let symbol: AppIcon
    @Binding var query: String
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    /// ⌘Return, when the panel has an alternative way to open the selected item.
    var onSubmitAlternate: (() -> Void)?
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    @FocusState private var focused: Bool

    var body: some View {
        let chrome = frame.onDialog()
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AppIconView(symbol, size: 24)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit(onSubmit)
                    .onKeyPress(.upArrow) { run(.up) }
                    .onKeyPress(.downArrow) { run(.down) }
                    // Plain Return goes through `onSubmit` of the field; only ⌘Return is handled here.
                    .onKeyPress(.return, phases: .down) { press in
                        press.modifiers.contains(.command) ? run(.commandReturn) : .ignored
                    }
                    // Esc is also caught in the window (`PaletteKeyboardView`), for when the field has no focus yet.
                    .onKeyPress(.escape) { run(.escape) }
                    .background { PaletteKeyboardView(onEscape: onClose) }
                    .accessibilityLabel(Text(prompt))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            ThinDivider(palette: chrome)
            content()
            ThinDivider(palette: chrome)
            footer()
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.chrome, chrome)
        .frame(width: 620)
        .background(chrome.chrome, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chrome.border))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
        .onAppear { focused = true }
        .onExitCommand(perform: onClose)
    }

    private func run(_ key: PaletteKeyboard.Key) -> KeyPress.Result {
        switch PaletteKeyboard.action(for: key, hasAlternate: onSubmitAlternate != nil) {
        case .move(let delta): onMove(delta)
        case .submitAlternate: onSubmitAlternate?()
        case .close: onClose()
        case nil: return .ignored
        }
        return .handled
    }
}

/// A scrolling list of rows with one selected; the selection scrolls into view.
struct PaletteList<Row: View>: View {
    let count: Int
    let selected: Int
    let height: CGFloat
    let onSelect: (Int) -> Void
    @ViewBuilder let row: (Int) -> Row
    @Environment(\.chrome) private var chrome

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(0..<count, id: \.self) { index in
                        // The keyboard stays in the search field (arrows and Return choose), so the row is a button
                        // for a click and for VoiceOver only.
                        Button {
                            onSelect(index)
                        } label: {
                            row(index)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RowTile(
                                        isSelected: index == selected, palette: chrome,
                                        selection: .init(Color.accentColor.opacity(0.22), over: chrome.chrome))
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .id(index)
                        .accessibilityAddTraits(index == selected ? .isSelected : [])
                    }
                }
                .padding(6)
            }
            .frame(height: height)
            .onChange(of: selected) { proxy.scrollTo(selected) }
        }
    }
}

/// What the panels show when there is no list.
struct PaletteMessage: View {
    let text: LocalizedStringKey
    var symbol: AppIcon?
    var height: CGFloat = 90

    var body: some View {
        VStack(spacing: 6) {
            if let symbol {
                AppIconView(symbol, size: 26.5).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: height)
        .padding(.horizontal, 16)
    }
}

/// The dimmed layer under the panel; a click on it closes the panel.
struct OverlayBackdrop<Panel: View>: View {
    let onClose: () -> Void
    @ViewBuilder var panel: () -> Panel

    var body: some View {
        ZStack(alignment: .top) {
            Button(action: onClose) {
                Color.black.opacity(0.12).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityHidden(true)
            panel().padding(.top, 70)
        }
        .transition(.opacity)
    }
}

/// After a panel closes the window has no first responder; the editor takes the keyboard back.
@MainActor
enum EditorFocus {
    static func restore() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard let window = NSApp.keyWindow, let content = window.contentView else { return }
            if let textView = editor(in: content) { window.makeFirstResponder(textView) }
        }
    }

    private static func editor(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView, textView.isEditable, !textView.isFieldEditor { return textView }
        for child in view.subviews {
            if let found = editor(in: child) { return found }
        }
        return nil
    }
}
