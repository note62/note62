import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// Settings › Menu Bar: the global shortcut of one action. Click the field and press the combination; Clear turns the
/// shortcut off, Default brings back the default one. A combination without ⌘, ⌥ or ⌃ and one another action uses are
/// refused, and a shortcut the system could not register is shown as such (`GlobalShortcut.failed`), never replaced
/// silently.
struct ShortcutRecorder: View {
    let action: CaptureDesk.GlobalAction
    let title: LocalizedStringKey

    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled
    @AppStorage private var stored: String?
    /// The other shortcuts decide whether the default of this one is free, so a change of them redraws the row.
    @AppStorage(CaptureDesk.GlobalAction.quickNote.storageKey) private var quickNote: String?
    @AppStorage(CaptureDesk.GlobalAction.newTask.storageKey) private var newTask: String?
    @State private var refusal: Refusal?
    @State private var monitor: Any?

    private enum Refusal {
        case noModifier
        case used(CaptureDesk.GlobalAction)
    }

    init(action: CaptureDesk.GlobalAction, title: LocalizedStringKey) {
        self.action = action
        self.title = title
        _stored = AppStorage(action.storageKey)
    }

    private var shortcut: CaptureDesk.Shortcut? {
        // Read so that SwiftUI follows them.
        _ = (stored, quickNote, newTask)
        return CaptureDesk.storedShortcut(for: action)
    }

    private var recording: Bool { GlobalShortcut.shared.recording == action }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(title) {
                HStack {
                    Button(action: toggleRecording) {
                        Text(label).frame(minWidth: 90)
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .accessibilityLabel(Text(title))
                    Button("Clear") { set("") }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        .disabled(shortcut == nil)
                    Button("Default", action: restoreDefault)
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        .disabled(stored == nil)
                }
            }
            if let refusal {
                message(refusal).foregroundStyle(chrome.dangerText)
            } else if let shortcut, GlobalShortcut.shared.failed[action] == shortcut {
                Text("This shortcut is already used by another app or the system. Choose another one.")
                    .foregroundStyle(chrome.dangerText)
            }
        }
        // Another row started recording, or this one stopped.
        .onChange(of: recording) { _, now in if !now { removeMonitor() } }
        .onDisappear(perform: stopRecording)
        // A disabled row (the icon turned off) must not keep taking the keys.
        .onChange(of: isEnabled) { _, enabled in if !enabled { stopRecording() } }
        // Closing the window does not always remove its views; the shortcuts must not stay off.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
    }

    private func message(_ refusal: Refusal) -> Text {
        switch refusal {
        case .noModifier: Text("Use ⌘, ⌥ or ⌃ together with a key.")
        case .used(let other): Text("This shortcut is already used by “\(Self.name(of: other))”. Choose another one.")
        }
    }

    private static func name(of action: CaptureDesk.GlobalAction) -> String {
        switch action {
        case .quickNote: String(localized: "Open Quick Note Window")
        case .newTask: String(localized: "New Task")
        case .newNote: String(localized: "New Note")
        case .today: String(localized: "Today’s Note")
        case .search: String(localized: "Search")
        }
    }

    private var label: String {
        if recording { return String(localized: "Press the keys…") }
        return shortcut?.display(spaceName: String(localized: "Space")) ?? String(localized: "Off")
    }

    private func set(_ value: String?) {
        stopRecording()
        refusal = nil
        stored = value
    }

    private func restoreDefault() {
        if let standard = action.defaultShortcut, let other = CaptureDesk.action(using: standard, besides: action) {
            stopRecording()
            refusal = .used(other)
        } else {
            set(nil)
        }
    }

    private func toggleRecording() {
        if recording {
            stopRecording()
            return
        }
        refusal = nil
        removeMonitor()
        GlobalShortcut.shared.recording = action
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
            if !candidate.isValid {
                refusal = .noModifier
            } else if let other = CaptureDesk.action(using: candidate, besides: action) {
                refusal = .used(other)
            } else {
                set(candidate.stored)
            }
            return nil
        }
    }

    private func stopRecording() {
        removeMonitor()
        if recording { GlobalShortcut.shared.recording = nil }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
