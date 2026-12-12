#if canImport(AppKit)
import AppKit
import Carbon.HIToolbox

/// The shortcuts of the size of the text (⌘+, ⌘−, ⌘0) that work whatever the keyboard layout is.
///
/// A menu shortcut is bound to a character, but the same key gives different characters in different layouts: on a
/// Czech keyboard "+" is on the key that is "1" on an American one and "-" is on another key, and under ⌘ the
/// system reports the digit. So the keys are found by what they type in the current layout without a modifier.
public enum TextSizeShortcut: Sendable, Equatable {
    case increase
    case decrease
    case reset

    /// The action of a key that types `character` without modifiers: "+" and "=" (⌘+ is ⌘⇧= on an American
    /// keyboard) make the text larger, "-" smaller, "0" the default size.
    public static func action(forCharacter character: String) -> TextSizeShortcut? {
        switch character {
        case "+", "=": .increase
        case "-": .decrease
        case "0": .reset
        default: nil
        }
    }

    /// The character the key `keyCode` types without modifiers in the keyboard layout `layout` (the data of
    /// `kTISPropertyUnicodeKeyLayoutData`); `nil` for a key that types nothing or a dead key.
    public static func character(forKeyCode keyCode: UInt16, layout: Data) -> String? {
        layout.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress else { return nil }
            let pointer = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeys: UInt32 = 0
            var length = 0
            var buffer = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                pointer, keyCode, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, buffer.count, &length, &buffer)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: buffer, count: length)
        }
    }

    /// The data of the layout the user types with now (when that is an input method without one, of the last
    /// keyboard layout that can type Latin letters).
    public static func currentLayout() -> Data? {
        for source in [
            TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue(),
            TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue(),
        ] {
            if let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
                return Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
            }
        }
        return nil
    }

    /// The layout with this input source id (`com.apple.keylayout.Czech`), if it is installed (tests).
    public static func layout(named id: String) -> Data? {
        let filter = [kTISPropertyInputSourceID: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
            let source = list.first,
            let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        return Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
    }

    /// The action of a key press: ⌘ (with Shift only on the "=" key) and a key that types one of the characters above in
    /// `layout`. A key that is a digit under ⌘ in the layout but types "+" without it (Czech) counts as "+".
    public static func action(modifiers: NSEvent.ModifierFlags, keyCode: UInt16, layout: Data) -> TextSizeShortcut? {
        let relevant = modifiers.intersection([.command, .shift, .option, .control])
        guard relevant == .command || relevant == [.command, .shift] else { return nil }
        guard let character = character(forKeyCode: keyCode, layout: layout) else { return nil }
        // Shift belongs to the shortcut only where "+" is typed with it: the "=" key (⌘+ is ⌘⇧= on an American
        // keyboard). ⌘⇧- and ⌘⇧0 are other shortcuts (the editor binds ⌘⇧- to "cancel the task").
        if relevant.contains(.shift), character != "=" { return nil }
        return action(forCharacter: character)
    }
}

/// Handles these shortcuts in the windows of the app that are the main window (the Settings window and panels
/// are not), before the menu sees the key: a menu item cannot be bound to a key by its code.
@MainActor
public final class TextSizeShortcutMonitor {
    private var token: Any?

    public init() {}

    /// Starts watching key presses; `handle` gets the action and returns whether it was done.
    public func start(handle: @escaping @MainActor (TextSizeShortcut) -> Bool) {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window?.isMainWindow == true, let layout = TextSizeShortcut.currentLayout(),
                let action = TextSizeShortcut.action(
                    modifiers: event.modifierFlags, keyCode: event.keyCode, layout: layout)
            else { return event }
            return MainActor.assumeIsolated { handle(action) } ? nil : event
        }
    }

    public func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}
#endif
