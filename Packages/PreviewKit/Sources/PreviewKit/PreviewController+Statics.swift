import Foundation

extension PreviewController {
    // MARK: navigation policy

    /// The page never navigates away: links are handled through messages. Allowed are the initial load of the
    /// app page, jumps to a fragment inside it (headings, table of contents, footnotes) and navigation inside
    /// sub-frames (PDF viewer).
    nonisolated static func allowsNavigation(to url: URL?, current: URL?, isMainFrame: Bool) -> Bool {
        if !isMainFrame { return true }
        guard let url else { return false }
        func bare(_ url: URL) -> String {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            return components?.string ?? url.absoluteString
        }
        guard bare(url) == PreviewSchemeHandler.pageURL else { return false }
        // first load (no current page yet) or a fragment of the current page; a reload of the same page is fine too
        guard let current else { return true }
        return bare(current) == bare(url)
    }

    /// The minute of `now` as `HH:mm` in the given time zone.
    public nonisolated static func timeString(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// Today as `yyyy-MM-dd` in the local calendar.
    /// Always the Gregorian calendar (task dates are ISO dates, whatever calendar the user's region uses), in the
    /// given time zone.
    public nonisolated static func todayString(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }
}
