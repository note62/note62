import AgentKit
import SharedUI
import SwiftUI

/// The button of the header with the model and the effort, e.g. "Sonnet 5.5 · Med". It opens a popover with the
/// models of the provider and a slider for the effort (docs/08, "Model a úsilí").
struct AgentModelButton: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome
    @State private var open = Self.opensAtStart

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(title).chromeFont(11).foregroundStyle(chrome.muted).lineLimit(1).fixedSize()
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(chrome.faint).accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(chrome.background, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(chrome.border))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help("Choose the model and the effort")
        .accessibilityLabel(Text("Model and effort \(title)"))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            AgentModelPopover(model: model).solidPopover()
        }
    }

    /// Debug builds: `-N62OpenModelPopover YES` opens the popover at once (for the screenshots).
    private static var opensAtStart: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "N62OpenModelPopover")
        #else
        false
        #endif
    }

    private var title: String {
        let name = AgentModelText.family(model.selectedModel)
        guard let effort = model.selectedEffort else { return name }
        return "\(name) · \(AgentModelText.short(effort))"
    }
}

/// The list of models with a check at the chosen one (a click changes the choice and keeps the popover) and the
/// effort as a slider with fixed steps.
private struct AgentModelPopover: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.modelOptions) { option in
                Button {
                    model.selectModel(option.id)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(chrome.accent)
                            .opacity(option.id == model.selectedModel ? 1 : 0)
                            .frame(width: 14)
                            .accessibilityHidden(true)
                        Text(verbatim: AgentModelText.name(option.id)).chromeFont(12).foregroundStyle(chrome.text)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option.id == model.selectedModel ? .isSelected : [])
            }
            if model.effortLevels.count > 1, let effort = model.selectedEffort {
                chrome.hairline.frame(height: 1).padding(.vertical, 6)
                effortRow(levels: model.effortLevels, selected: effort)
            }
        }
        .padding(.vertical, 6)
        .frame(width: 240)
    }

    private func effortRow(levels: [AgentEffort], selected: AgentEffort) -> some View {
        let index = levels.firstIndex(of: selected) ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Effort").chromeFont(11).foregroundStyle(chrome.muted)
                Spacer()
                Text(AgentModelText.name(selected)).chromeFont(11, .medium).foregroundStyle(chrome.text)
            }
            Slider(
                value: Binding(
                    get: { Double(index) },
                    set: { model.selectEffort(levels[min(max(Int($0.rounded()), 0), levels.count - 1)]) }),
                in: 0...Double(levels.count - 1), step: 1
            )
            .tint(chrome.accent)
            .accessibilityLabel(Text("Effort"))
            .accessibilityValue(Text(AgentModelText.name(selected)))
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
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
