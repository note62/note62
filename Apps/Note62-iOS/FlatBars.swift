import EditorKit
import SharedUI
import SwiftUI
import ThemeKit
import UIKit

// The bars and the other flat chrome of the iPhone and the iPad (docs/09): opaque in the color of the frame with a hairline, the
// buttons on them without the glass plates of the system. Every screen with a bar and every item of a bar goes
// through this file; `BarRulesSourceTests` checks it.

/// A toolbar item without the shared glass plate.
struct FlatToolbarItem<Content: View>: ToolbarContent {
    var placement: ToolbarItemPlacement = .automatic
    @ViewBuilder let content: () -> Content

    var body: some ToolbarContent {
        ToolbarItem(placement: placement, content: content).sharedBackgroundVisibility(.hidden)
    }
}

/// A group of toolbar items without the shared glass plate.
struct FlatToolbarItemGroup<Content: View>: ToolbarContent {
    var placement: ToolbarItemPlacement = .automatic
    @ViewBuilder let content: () -> Content

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: placement, content: content).sharedBackgroundVisibility(.hidden)
    }
}

private struct FlatBar: ViewModifier {
    @Environment(\.themePalette) private var palette
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel

    func body(content: Content) -> some View {
        // Over a gradient the bar paints nothing: the gradient of the screen or of the column goes under it.
        // The same over the colored panel of the iPad.
        if palette.paintsGradient || isOnColoredPanel {
            let scheme = isOnColoredPanel ? palette.contentColorScheme : palette.barColorScheme
            content.toolbarColorScheme(scheme == palette.colorScheme ? nil : scheme, for: .navigationBar)
        } else {
            let fill = palette.scoped(to: .toolbar).chrome
            content
                .toolbarBackground(fill, for: .navigationBar, .bottomBar)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar, .bottomBar)
                .toolbarColorScheme(palette.barColorScheme, for: .navigationBar, .bottomBar)
                .overlay(alignment: .top) { WindowLine(palette: palette) }
        }
    }
}

extension View {
    /// The bar of a screen of a navigation stack; on the screen itself, not on the stack.
    func flatBar() -> some View { modifier(FlatBar()) }

    /// The bar of a sheet or a page with words on both sides of its title. A title with no room for one line takes two
    /// smaller ones; one that fits looks like the title of the system.
    func flatBar(title: Text) -> some View {
        navigationTitle(title)
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { FlatToolbarItem(placement: .principal) { FlatTitle(title: title) } }
    }

    /// The back button of a pushed screen without the plate of the system; on every destination of a navigation
    /// stack.
    func flatBack() -> some View { modifier(FlatBack()) }

    /// The same button on a screen that is not pushed but lies beside another one (docs/09, "Three screens"). `nil`:
    /// there is nothing to go back to.
    func flatBack(action: (() -> Void)?) -> some View {
        toolbar {
            if let action { FlatToolbarItem(placement: .topBarLeading) { BackButton(action: action) } }
        }
    }

    /// The search field of a screen, between its bar and `content`; after `.flatBar()`, so the hairline of the bar
    /// goes under the field. `onPage`: under something else than the bar, in the color of the page.
    func flatSearch(
        text: Binding<String>, prompt: LocalizedStringKey = "Search", focus: FocusState<Bool>.Binding,
        onPage: Bool = false
    ) -> some View {
        VStack(spacing: 0) {
            FlatSearchField(text: text, prompt: prompt, focus: focus, onPage: onPage)
            scrollDismissesKeyboard(.interactively)
        }
    }

    /// The opaque background of a sheet or a popover; the system makes one of a part of the height of glass.
    func flatSheet() -> some View { modifier(FlatSheet()) }
}

extension ThemePalette {
    /// The date sheet of EditorKit does not know the palette of the app.
    var dateSheetColors: DateSheetColors {
        DateSheetColors(
            background: background, bar: scoped(to: .toolbar).chrome, accent: accent,
            scheme: paintedBarColorScheme, states: stateColors)
    }
}

private struct FlatSheet: ViewModifier {
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content.presentationBackground(palette.background)
    }
}

/// A flat search field in the colors of the theme (docs/09): the field of `.searchable` is a glass plate that cannot
/// be changed. It behaves like that one: a button inside clears the text, the one beside it ends the search.
private struct FlatSearchField: View {
    @Binding var text: String
    let prompt: LocalizedStringKey
    let focus: FocusState<Bool>.Binding
    let onPage: Bool
    @Environment(\.themePalette) private var palette

    private var inset: CGFloat { onPage ? 14 : 12 }

    var body: some View {
        HStack(spacing: 0) {
            field
            if focus.wrappedValue || !text.isEmpty {
                button(.close, label: "Cancel") {
                    text = ""
                    focus.wrappedValue = false
                }
                .foregroundStyle(palette.accentText)
            }
        }
        .padding(.leading, inset)
        .padding(.trailing, focus.wrappedValue || !text.isEmpty ? 2 : inset)
        .padding(.top, onPage ? 6 : 4)
        .padding(.bottom, onPage ? 0 : 4)
        .background(background.ignoresSafeArea(edges: .horizontal))
    }

    private var background: Color {
        if onPage { return palette.underGradient(palette.background) }
        return palette.paintsGradient ? .clear : palette.scoped(to: .toolbar).chrome
    }

    private var field: some View {
        HStack(spacing: 8) {
            AppIconView(.search)
                .foregroundStyle(palette.muted)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .foregroundStyle(palette.text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused(focus)
                .accessibilityAddTraits(.isSearchField)
            if !text.isEmpty {
                button(.closeCircle, label: "Clear Text") {
                    text = ""
                    focus.wrappedValue = true
                }
                .foregroundStyle(palette.muted)
            }
        }
        .padding(.leading, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = true }
        // On a page the field is drawn 36 pt high; all of its 44 pt take the touch.
        .background { palette.rect(8).fill(palette.field.fill).padding(.vertical, onPage ? 4 : 0) }
        .overlay { palette.rect(8).strokeBorder(palette.field.border).padding(.vertical, onPage ? 4 : 0) }
    }

    private func button(_ icon: AppIcon, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AppIconView(icon)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

private struct FlatTitle: View {
    let title: Text

    var body: some View {
        title
            .font(.headline)
            // The title of the system keeps its size with every text size.
            .dynamicTypeSize(.large)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            // The bar would give it the height of one line, so the second one would have no room.
            .frame(height: 36)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The back button of the system cannot lose its plate, so the screen has its own one. The system then refuses the
/// swipe back, which `PopGestures` turns on again.
private struct FlatBack: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden()
            .toolbar {
                FlatToolbarItem(placement: .topBarLeading) { BackButton { dismiss() } }
            }
            .accessibilityAction(.escape) { dismiss() }
            .background(PopGestures())
    }
}

private struct BackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { AppIconView(.chevronLeft) }.accessibilityLabel(Text("Back"))
    }
}

/// Gives the two gestures of the navigation controller that go back (from the edge, and from the content) our own
/// delegate. Public API only.
private struct PopGestures: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            navigationController.map(PopDelegate.install)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController.map(PopDelegate.install)
        }
    }
}

/// Lets a gesture begin only over a pushed screen with no transition running: one that begins on the first screen
/// leaves the stack frozen.
private final class PopDelegate: NSObject, UIGestureRecognizerDelegate {
    /// One for each navigation controller, kept as long as it lives.
    private static let delegates = NSMapTable<UINavigationController, PopDelegate>.weakToStrongObjects()

    private weak var navigation: UINavigationController?

    private init(_ navigation: UINavigationController) {
        self.navigation = navigation
    }

    static func install(on navigation: UINavigationController) {
        let delegate = delegates.object(forKey: navigation) ?? PopDelegate(navigation)
        delegates.setObject(delegate, forKey: navigation)
        for gesture in [navigation.interactivePopGestureRecognizer, navigation.interactiveContentPopGestureRecognizer] {
            gesture?.delegate = delegate
            gesture?.isEnabled = true
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let navigation else { return false }
        return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
    }
}
