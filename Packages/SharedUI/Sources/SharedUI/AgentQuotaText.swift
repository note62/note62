import AgentKit
import Foundation

/// The words of the limits in the status bar (docs/09), in the language of the app. They are looked up in the string
/// catalog of the app, like the other texts of `SharedUI`. Numbers, times and dates follow `locale`.
public enum AgentQuotaText {
    /// The short text after the icon of the agent, for example "Context 27 %  ·  5 h 72 %, resets 18:30"; `nil` when
    /// there is nothing to say.
    public static func compact(
        _ summary: AgentQuotaSummary, now: Date, locale: Locale = .current, calendar: Calendar = .current
    ) -> String? {
        var parts: [String] = []
        if let percent = summary.contextPercent {
            parts.append(String(localized: "Context \(percentText(percent, locale))"))
        }
        if let window = summary.primaryWindow {
            var text = shortName(window.kind)
            if window.isRejected {
                text += " " + String(localized: "limit reached")
            } else if let percent = window.percent {
                text += " " + percentText(percent, locale)
            }
            if let reset = window.resetsAt {
                text +=
                    ", " + String(localized: "resets \(timeText(reset, now: now, locale: locale, calendar: calendar))")
            }
            parts.append(text)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    /// The tooltip: one line for the context, the cost and each window, then the age of the report and what the
    /// refresh does. The model of the panel decides `canRefresh`.
    public static func detail(
        _ summary: AgentQuotaSummary, now: Date, canRefresh: Bool, locale: Locale = .current,
        calendar: Calendar = .current
    ) -> String {
        var lines: [String] = []
        if let used = summary.contextUsed {
            let numbers = [used, summary.contextSize].compactMap { $0 }.map { $0.formatted(.number.locale(locale)) }
            if let percent = summary.contextPercent {
                lines.append(
                    String(
                        localized:
                            "Context window: \(percentText(percent, locale)) used (\(numbers.joined(separator: " / ")))"
                    ))
            } else {
                lines.append(String(localized: "Context window: \(numbers[0]) used"))
            }
        }
        for window in summary.windows {
            lines.append(windowLine(window, now: now, locale: locale, calendar: calendar))
        }
        if let cost = summary.cost {
            let amount = cost.amount.formatted(.currency(code: cost.currency).locale(locale))
            lines.append(String(localized: "Cost of the session: \(amount)"))
        }
        let age = relative(summary.updatedAt, to: now, locale: locale)
        lines.append(String(localized: "Reported \(age)"))
        if !canRefresh {
            lines.append(
                String(
                    localized:
                        "The limits refresh with the next reply of the agent. Asking for them would cost a request."))
        }
        return lines.joined(separator: "\n")
    }

    /// The help of the refresh icon.
    public static func refreshHelp(
        _ summary: AgentQuotaSummary, now: Date, canRefresh: Bool, locale: Locale = .current
    ) -> String {
        if canRefresh { return String(localized: "Read the limits again") }
        let age = relative(summary.updatedAt, to: now, locale: locale)
        return String(
            localized: "Refreshes with the next reply of the agent (it asks no model). Last reported \(age).")
    }

    // MARK: Pieces

    private static func windowLine(
        _ window: AgentQuotaSummary.Window, now: Date, locale: Locale, calendar: Calendar
    ) -> String {
        var details: [String] = []
        if window.isRejected { details.append(String(localized: "limit reached")) }
        if let percent = window.percent {
            details.append(String(localized: "\(percentText(percent, locale)) used"))
        }
        if let remaining = window.remaining {
            let left = remaining.formatted(.number.locale(locale))
            if let limit = window.limit {
                details.append(String(localized: "\(left) of \(limit.formatted(.number.locale(locale))) left"))
            } else {
                details.append(String(localized: "\(left) left"))
            }
        }
        if let reset = window.resetsAt {
            details.append(String(localized: "resets \(timeText(reset, now: now, locale: locale, calendar: calendar))"))
        }
        let name = longName(window.kind)
        guard !details.isEmpty else { return name }
        let list = details.joined(separator: ", ")
        return String(localized: "agent.limitDetails", defaultValue: "\(name): \(list)")
    }

    private static func shortName(_ kind: AgentLimitWindow.Kind) -> String {
        switch kind {
        case .fiveHour: String(localized: "5 h")
        case .sevenDay: String(localized: "7 d")
        case .sevenDaySonnet: String(localized: "7 d Sonnet")
        case .sevenDayOpus: String(localized: "7 d Opus")
        case .overage: String(localized: "Extra usage")
        case .requests: String(localized: "Requests")
        case .tokens: String(localized: "Tokens")
        case .inputTokens: String(localized: "Input tokens")
        case .outputTokens: String(localized: "Output tokens")
        case .other(let name): agentName(name)
        }
    }

    private static func longName(_ kind: AgentLimitWindow.Kind) -> String {
        switch kind {
        case .fiveHour: String(localized: "Five-hour window")
        case .sevenDay: String(localized: "Seven-day window")
        case .sevenDaySonnet: String(localized: "Seven-day window (Sonnet)")
        case .sevenDayOpus: String(localized: "Seven-day window (Opus)")
        default: shortName(kind)
        }
    }

    /// The name of a window of a newer agent is its text: shortened and without line breaks.
    private static func agentName(_ name: String) -> String {
        let flat = name.replacingOccurrences(of: "_", with: " ").filter { !$0.isNewline }
        return String(flat.prefix(24))
    }

    private static func percentText(_ percent: Int, _ locale: Locale) -> String {
        (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    /// A time of today as the time, a later day with its date.
    private static func timeText(_ date: Date, now: Date, locale: Locale, calendar: Calendar) -> String {
        let sameDay = calendar.isDate(date, inSameDayAs: now)
        var style = Date.FormatStyle(date: sameDay ? .omitted : .abbreviated, time: .shortened, calendar: calendar)
        style.timeZone = calendar.timeZone
        return date.formatted(style.locale(locale))
    }

    private static func relative(_ date: Date, to now: Date, locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
