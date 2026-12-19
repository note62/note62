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
            ForEach(model.modelOptions) { option in
                Toggle(isOn: choice(option.id == model.selectedModel, { model.selectModel(option.id) })) {
                    Text(verbatim: AgentModelText.name(option.id))
                }
            }
            if model.effortLevels.count > 1, let effort = model.selectedEffort {
                Divider()
                ForEach(model.effortLevels, id: \.self) { level in
                    Toggle(isOn: choice(level == effort, { model.selectEffort(level) })) {
                        Text(verbatim: AgentModelText.name(level))
                    }
                }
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

    /// A menu item that is the one chosen option of its group: checked when chosen, choosing it selects it.
    private func choice(_ isChosen: Bool, _ select: @escaping () -> Void) -> Binding<Bool> {
        Binding(get: { isChosen }, set: { if $0 { select() } })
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
