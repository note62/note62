import AgentKit
import SharedUI
import SwiftUI

/// The button in the header with the model and the effort, e.g. "Sonnet 5.5 · Med". It opens a native menu with the
/// models of the provider and the effort levels, each as a group with a check at the chosen one, drawn by the system
/// like in any menu (docs/08, "Model a úsilí").
struct AgentModelButton: View {
    let model: AgentPanelModel

    var body: some View {
        Menu {
            Picker(
                "Model",
                selection: Binding(get: { model.selectedModel }, set: { model.selectModel($0) })
            ) {
                ForEach(model.modelOptions) { option in
                    Text(verbatim: AgentModelText.name(option.id)).tag(option.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if model.effortLevels.count > 1, let effort = model.selectedEffort {
                Divider()
                Picker(
                    "Effort",
                    selection: Binding(get: { effort }, set: { model.selectEffort($0) })
                ) {
                    ForEach(model.effortLevels, id: \.self) { level in
                        Text(verbatim: AgentModelText.name(level)).tag(level)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            AgentModelChipLabel(title: title)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
        .help("Choose the model and the effort")
        .accessibilityLabel(Text("Model and effort \(title)"))
    }

    private var title: String {
        let name = AgentModelText.family(model.selectedModel)
        guard let effort = model.selectedEffort else { return name }
        return "\(name) · \(AgentModelText.short(effort))"
    }
}

/// The names of the models and of the effort levels as the panel shows them.
@MainActor enum AgentModelText {
    /// "claude-sonnet-5-5" as "Claude Sonnet 5.5"; other IDs as they are.
    static func name(_ id: String) -> String { AgentSettingsModel.displayName(ofModel: id) }

    /// The name without the brand: "Sonnet 5.5".
    static func shortName(_ id: String) -> String {
        let full = name(id)
        return full.hasPrefix("Claude ") ? String(full.dropFirst("Claude ".count)) : full
    }

    /// The family only, so the button fits the header: "Sonnet".
    static func family(_ id: String) -> String {
        shortName(id).split(separator: " ").first.map(String.init) ?? id
    }

    static func name(_ effort: AgentEffort) -> String {
        switch effort {
        case .low: String(localized: "Low")
        case .medium: String(localized: "Medium")
        case .high: String(localized: "High")
        case .xhigh: String(localized: "Extra High")
        case .max: String(localized: "Max")
        }
    }

    static func short(_ effort: AgentEffort) -> String {
        switch effort {
        case .low: String(localized: "Low")
        case .medium: String(localized: "Med")
        case .high: String(localized: "High")
        case .xhigh: String(localized: "XHigh")
        case .max: String(localized: "Max")
        }
    }
}
