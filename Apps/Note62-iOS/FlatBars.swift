import SharedUI
import SwiftUI
import ThemeKit
import UIKit

// The bars of the iPhone and the iPad (docs/09, "Lišty"): opaque in the color of the frame with a hairline, the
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

    func body(content: Content) -> some View {
        // Over a gradient the bar paints nothing: the gradient of the screen or of the column goes under it.
        if palette.paintsGradient {
            content
        } else {
            let fill = palette.scoped(to: .toolbar).chrome
            content
                .toolbarBackground(fill, for: .navigationBar, .bottomBar)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar, .bottomBar)
                .toolbarColorScheme(palette.colorScheme, for: .navigationBar, .bottomBar)
                .overlay(alignment: .top) { ThinDivider(palette: palette) }
        }
    }
}

extension View {
    /// The bar of a screen of a navigation stack; on the screen itself, not on the stack.
    func flatBar() -> some View { modifier(FlatBar()) }

    /// The back button of a pushed screen without the plate of the system; on every destination of a navigation
    /// stack.
    func flatBack() -> some View { modifier(FlatBack()) }
}

/// The back button of the system cannot lose its plate, so the screen has its own one. The system then refuses the
/// swipe back, which `PopGestures` turns on again.
private struct FlatBack: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden()
            .toolbar {
                FlatToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        AppIconView(.chevronLeft)
                    }
                    .accessibilityLabel(Text("Back"))
                }
            }
            .accessibilityAction(.escape) { dismiss() }
            .background(PopGestures())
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
