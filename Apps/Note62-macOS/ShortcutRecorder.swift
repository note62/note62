import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// Settings › General: the global shortcut that opens the capture desk. Click the field and press the combination;
/// Clear turns the shortcut off, Default brings back ⌥⌘N. A combination without ⌘, ⌥ or ⌃ is refused, and a shortcut
/// the system could not register is shown as such (`GlobalShortcut.failed`), never replaced silently.
struct ShortcutRecorder: View {
    @Environment(\.chrome) private var chrome
    @AppStorage(CaptureDesk.shortcutKey) private var stored: String?
    @State private var recording = false
    @State private var refused = false
    @State private var monitor: Any?

    private var shortcut: CaptureDesk.Shortcut? {
        guard let stored else { return .standard }
        return CaptureDesk.Shortcut(stored: stored)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Shortcut") {
                HStack {
                    Button(action: toggleRecording) {
                        Text(label).frame(minWidth: 90)
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .accessibilityLabel(Text("Shortcut"))
                    Button("Clear") { set("") }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        .disabled(shortcut == nil)
                    Button("Default") { set(nil) }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        .disabled(stored == nil)
                }
            }
            if refused {
                Text("Use ⌘, ⌥ or ⌃ together with a key.").foregroundStyle(.red)
            } else if let shortcut, GlobalShortcut.shared.failed == shortcut {
                Text("This shortcut is already used by another app or the system. Choose another one.")
                    .foregroundStyle(.red)
            }
        }
        .onDisappear(perform: stopRecording)
    }

    private var label: String {
        if recording { return String(localized: "Press the keys…") }
        return shortcut?.display(spaceName: String(localized: "Space")) ?? String(localized: "Off")
    }

    private func set(_ value: String?) {
        stopRecording()
        stored = value
    }

    private func toggleRecording() {
        if recording {
            stopRecording()
            return
        }
        refused = false
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Esc alone cancels.
            let flags = event.modifierFlags
            let held: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
            if event.keyCode == 53, flags.isDisjoint(with: held) {
                stopRecording()
                return nil
            }
            var modifiers = 0
            if flags.contains(.command) { modifiers |= CaptureDesk.Shortcut.command }
            if flags.contains(.option) { modifiers |= CaptureDesk.Shortcut.option }
            if flags.contains(.control) { modifiers |= CaptureDesk.Shortcut.control }
            if flags.contains(.shift) { modifiers |= CaptureDesk.Shortcut.shift }
            let candidate = CaptureDesk.Shortcut(
                keyCode: Int(event.keyCode), modifiers: modifiers, label: event.charactersIgnoringModifiers)
            if candidate.isValid {
                set(candidate.stored)
            } else {
                refused = true
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}
