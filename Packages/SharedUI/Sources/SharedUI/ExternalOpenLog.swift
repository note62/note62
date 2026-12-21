import Foundation
import OSLog

/// The way of a file that Finder opens into a window (issue #1022): received, queued, a window asked for, delivered
/// to a window, read, shown in a card, closed (and why), carried into the session of a vault opened again. PreviewKit
/// writes the render and the place of the web view in the same category. Never a path, a name or a text of a file:
/// only counts, sizes, reasons and short identities of windows.
///
/// `log stream --predicate 'category == "external-open" || category == "preview-lifecycle"'`
enum ExternalOpenLog {
    static let log = Logger(subsystem: "app.note62", category: "external-open")

    /// A short identity of a window (its model) or a session for the log; it means nothing outside one run.
    static func id(_ object: AnyObject?) -> String {
        guard let object else { return "none" }
        return String(UInt(bitPattern: ObjectIdentifier(object).hashValue) & 0xFFFFFF, radix: 16)
    }

    static func notice(_ message: String) {
        log.notice("\(message, privacy: .public)")
    }

    static func error(_ message: String) {
        log.error("\(message, privacy: .public)")
    }
}
