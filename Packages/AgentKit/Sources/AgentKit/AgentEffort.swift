import Foundation

/// How much a model thinks before it answers (docs/08, "Model a úsilí"). The providers map it to their own
/// parameter: Claude `output_config.effort`, OpenAI `reasoning_effort`, Gemini `thinkingConfig.thinkingBudget`.
public enum AgentEffort: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case low
    case medium
    case high
    case xhigh
    case max

    public static func < (left: AgentEffort, right: AgentEffort) -> Bool {
        allCases.firstIndex(of: left)! < allCases.firstIndex(of: right)!
    }

    /// The nearest level the list has (a level the model does not support falls to the closest one).
    public func nearest(in levels: [AgentEffort]) -> AgentEffort? {
        if levels.contains(self) { return self }
        let index = Self.allCases.firstIndex(of: self)!
        return levels.min {
            abs(Self.allCases.firstIndex(of: $0)! - index) < abs(Self.allCases.firstIndex(of: $1)! - index)
        }
    }
}

/// A model the panel offers, with the effort levels it supports (none: the model has no such setting).
public struct ModelOption: Sendable, Hashable, Identifiable {
    public var id: String
    public var efforts: [AgentEffort]

    public init(id: String, efforts: [AgentEffort]) {
        self.id = id
        self.efforts = efforts
    }
}

extension ProviderKind {
    /// The effort levels a model supports. Unknown models (typed by the person) have none.
    public func efforts(ofModel model: String) -> [AgentEffort] {
        switch self {
        case .anthropic:
            guard model.hasPrefix("claude-") else { return [] }
            // Older generations have no effort setting (Opus 4.5 has the three basic levels); the 4.6 family has
            // no `xhigh`.
            if model.contains("opus-4-5") { return [.low, .medium, .high] }
            if model.contains("-4-5") || model.contains("-3-") { return [] }
            if model.contains("-4-6") { return [.low, .medium, .high, .max] }
            return AgentEffort.allCases
        case .openAI:
            let reasoning = model.hasPrefix("gpt-5") || ["o1", "o3", "o4"].contains { model.hasPrefix($0) }
            return reasoning ? [.low, .medium, .high] : []
        case .gemini:
            let thinking = model.hasPrefix("gemini-2.5") && !model.contains("lite")
            return thinking ? [.low, .medium, .high] : []
        case .ollama:
            return []
        }
    }

    /// The level the provider uses when none is sent (High for Claude, except the models whose default is Medium).
    public func defaultEffort(ofModel model: String) -> AgentEffort {
        switch self {
        case .anthropic: model.contains("opus-5-5") || model.contains("haiku-5-5") ? .medium : .high
        default: .medium
        }
    }

    /// The effort a request carries: the stored level or the default one, moved to the nearest level the model has
    /// (`nil` for a model without the setting). The panel shows the same level it sends.
    public func resolvedEffort(stored: AgentEffort?, model: String) -> AgentEffort? {
        (stored ?? defaultEffort(ofModel: model)).nearest(in: efforts(ofModel: model))
    }

    /// The models the panel offers: the built-in list and the model of the settings when it is not in it.
    public func modelOptions(including current: String? = nil) -> [ModelOption] {
        var ids = knownModels
        if let current, !current.isEmpty, !ids.contains(current) { ids.append(current) }
        return ids.map { ModelOption(id: $0, efforts: efforts(ofModel: $0)) }
    }

    /// The thinking budget of Gemini for a level.
    static func geminiThinkingBudget(_ effort: AgentEffort) -> Int {
        switch effort {
        case .low: 1024
        case .medium: 8192
        default: 24576
        }
    }

}
