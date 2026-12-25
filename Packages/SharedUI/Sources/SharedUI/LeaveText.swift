import Foundation

/// The question before the typed text that cannot be written is discarded (``AppModel/confirmDiscard``).
public enum LeaveText {
    public static var title: String { String(localized: "Unsaved text would be lost") }
    public static var stay: String { String(localized: "Stay") }
    public static var discard: String { String(localized: "Discard Text") }

    public static func message(_ notes: [String]) -> String {
        let list = ListFormatter.localizedString(byJoining: notes)
        return String(
            localized: """
                The text of these notes could not be saved, not even as a copy beside the note: \(list). \
                If you continue, the text is discarded. Stay and copy the text first, or remove what blocks saving \
                (a full disk, a disconnected drive, missing permission, a locked vault).
                """)
    }
}
