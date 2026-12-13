/// The recurrences a menu offers (docs/07): every day, week, month and year. Any other recurrence written by hand
/// (`every 2 weeks`, `every mon,thu`) is not a preset; a menu shows it as one more checked entry.
extension TaskRecurrence {
    /// Every day, every week, every month, every year, in this order.
    public static let presets: [TaskRecurrence] = Unit.allCases.map { .interval(count: 1, unit: $0) }

    /// Whether this is one of ``presets``.
    public var isPreset: Bool { Self.presets.contains(self) }
}
