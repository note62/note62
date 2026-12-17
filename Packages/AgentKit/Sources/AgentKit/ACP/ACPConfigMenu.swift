import Foundation

/// Which of the options an agent announces the menu of the model offers: only the model and the effort (the level of
/// thinking), nothing else. The switches on/off, the choice of a subagent and the custom options of an agent are not
/// offered, not shown and not set by the client, so the agent keeps its own default for them.
extension ACPConfigOption {
    /// What an option is for the menu of the model.
    public enum MenuRole: Sendable, Equatable {
        case model
        case effort
    }

    /// The role of the option, `nil` when it is neither the model nor the effort. The category of the protocol
    /// decides (`model`, `thought_level`); only an option without any category is told by its id (`model`, `effort`,
    /// `reasoning`). An option of another category is never guessed from its id.
    public var menuRole: MenuRole? {
        switch category {
        case Self.modelCategory: return .model
        case Self.effortCategory: return .effort
        case nil:
            switch id.lowercased() {
            case "model": return .model
            case "effort", "reasoning": return .effort
            default: return nil
            }
        default: return nil
        }
    }

    /// The options the menu works with: those of the model and of the effort, the model first, each in the order of
    /// the agent. A tier that is part of the model (Copilot Fusion Standard / High / Max) stays when the agent
    /// announces it as an option of the model or of the effort.
    public static func menuOptions(_ options: [ACPConfigOption]) -> [ACPConfigOption] {
        options.filter { $0.menuRole == .model } + options.filter { $0.menuRole == .effort }
    }
}
