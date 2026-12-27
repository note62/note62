#if canImport(UIKit) && !canImport(AppKit)
import Testing
import ThemeKit
import UIKit

@testable import EditorKit

/// The color of the bar under the round corners of the keyboard (#1362). What the keyboard itself shows there
/// only a device or a picture of the simulator can tell; here: what lies in the window behind it, and when.
@MainActor @Suite(.serialized) struct KeyboardCornerFillTests {
    @MainActor private struct Editor {
        let controller: EditorController
        let window: UIWindow
        var textView: EditorTextView { controller.textView }

        init(appearance: Appearance = .light, window style: UIUserInterfaceStyle = .light) {
            let session = EditorSession(text: "text\n", clock: ManualClock())
            controller = EditorController(
                session: session, configuration: EditorConfiguration(), appearance: appearance)
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            window.overrideUserInterfaceStyle = style
            let root = UIViewController()
            window.rootViewController = root
            window.isHidden = false
            controller.textView.frame = root.view.bounds
            root.view.addSubview(controller.textView)
            window.layoutIfNeeded()
        }

        var fill: KeyboardCornerFill? {
            window.subviews.compactMap { $0 as? KeyboardCornerFill }.first
        }
    }

    @Test(arguments: [
        (Appearance.light, UIUserInterfaceStyle.light), (.dark, .dark), (.light, .dark),
    ])
    func theColorOfTheBarLiesUnderTheKeyboard(note: Appearance, app: UIUserInterfaceStyle) throws {
        let editor = Editor(appearance: note, window: app)
        defer { editor.window.isHidden = true }
        #expect(editor.fill == nil)
        // A hardware keyboard of the machine leaves the editor without the bar.
        editor.textView.inputAccessoryView = editor.controller.accessoryBar
        #expect(editor.textView.becomeFirstResponder())
        let fill = try #require(editor.fill)
        editor.window.layoutIfNeeded()
        let traits = editor.textView.traitCollection
        let bar = try #require(editor.controller.accessoryBar.backgroundColor)
        let strip = try #require(fill.strip.backgroundColor)
        #expect(strip.resolvedColor(with: traits) == bar.resolvedColor(with: traits))
        #expect(!fill.isUserInteractionEnabled)
        #expect(fill.accessibilityElementsHidden)
        // Across the window, from the keyboard to the bottom edge; without a keyboard on screen it has no height,
        // the safe area under it included.
        #expect(fill.frame == editor.window.bounds)
        #expect(fill.strip.frame.width == editor.window.bounds.width)
        #expect(fill.strip.frame.maxY == editor.window.bounds.maxY)
        #expect(fill.strip.frame.height == 0)
    }

    @Test func itStaysWhileTheKeyboardOfTheEditorSlidesAway() {
        let editor = Editor()
        defer { editor.window.isHidden = true }
        editor.textView.inputAccessoryView = editor.controller.accessoryBar
        _ = editor.textView.becomeFirstResponder()
        _ = editor.textView.resignFirstResponder()
        #expect(editor.fill != nil, "gone before the keyboard is")
        NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        #expect(editor.fill == nil)
    }

    @Test func theKeyboardOfAnotherFieldGetsNoColor() {
        let editor = Editor()
        defer { editor.window.isHidden = true }
        editor.textView.inputAccessoryView = editor.controller.accessoryBar
        _ = editor.textView.becomeFirstResponder()
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 44))
        editor.window.rootViewController?.view.addSubview(field)
        #expect(field.becomeFirstResponder())
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        #expect(editor.fill == nil)
    }

    @Test func aHardwareKeyboardLeavesNoStrip() {
        let editor = Editor()
        defer { editor.window.isHidden = true }
        editor.textView.inputAccessoryView = editor.controller.accessoryBar
        _ = editor.textView.becomeFirstResponder()
        #expect(editor.fill != nil)
        // What the editor does when a hardware keyboard is attached.
        editor.textView.inputAccessoryView = nil
        #expect(editor.fill == nil)
    }

    @Test func itGoesWithTheEditor() {
        let editor = Editor()
        defer { editor.window.isHidden = true }
        editor.textView.inputAccessoryView = editor.controller.accessoryBar
        _ = editor.textView.becomeFirstResponder()
        editor.textView.removeFromSuperview()
        #expect(editor.fill == nil)
    }
}
#endif
