import AppIntents

/// The New Note button of the widgets (docs/10). It is an intent and not a link: it writes a file, which a link from a
/// web page must not do. Compiled into the app and the widgets; the system brings the app to the front and runs it
/// there.
struct WidgetNewNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "New Note"
    /// Only the button of a widget: Shortcuts and Siri have New Note of their own.
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .foreground(.immediate)

    /// Set by the app at its start; the widgets never run the intent.
    @MainActor static var run: (@MainActor () -> Void)?

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.run?()
        return .result()
    }
}
