import AgentKit
import SharedUI
import SwiftUI

/// What the row under the message field shows left of Send (docs/08, "Model a úsilí"): the button with the model and the
/// effort of the direct API, or of an ACP agent when it announces them. An agent with nothing to choose has none.
struct AgentModelBar: View {
    let model: AgentPanelModel

    var body: some View {
        if model.offersModelChoice {
            AgentModelButton(model: model)
        } else if model.offersACPModelChoice, let title = model.acpModelTitle {
            AgentACPModelButton(model: model, title: title)
        } else if model.acpModelOption != nil, let title = model.acpModelTitle {
            // The agent announces its model but there is nothing to choose from (Copilot: one "Auto"): only a label.
            AgentModelChipLabel(title: title, showsChevron: false)
                .accessibilityLabel(Text("Model and effort \(title)"))
        }
    }
}

/// The look of the button with a model: the title and a chevron.
struct AgentModelChipLabel: View {
    let title: String
    var showsChevron = true
    @Environment(\.chrome) private var frameChrome

    /// The card draws its own background: it has the general palette, not the one of the part it lies in.
    private var chrome: ChromePalette { frameChrome.scoped(to: .page) }

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title).chromeFont(11).foregroundStyle(chrome.muted).lineLimit(1)
            if showsChevron {
                AppIconView(.chevronDown, size: 9)
                    .foregroundStyle(chrome.faint).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .pageSurface(in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(chrome.border))
        .contentShape(RoundedRectangle(cornerRadius: 7))
    }
}

/// The button of an ACP agent: its native menu lists the values of the model and of the effort as the agent
/// announced them, each option as a group with a check at the current value, drawn by the system.
struct AgentACPModelButton: View {
    let model: AgentPanelModel
    let title: String

    var body: some View {
        let sections = model.acpChoiceOptions
        Menu {
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, option in
                if index > 0 { Divider() }
                Picker(
                    option.name,
                    selection: Binding(
                        get: { option.currentValue },
                        set: { model.selectACPChoice(option: option.id, value: $0) })
                ) {
                    // A group the agent made is a heading of its own; values without one stay as they are.
                    ForEach(Self.runs(of: option.choices), id: \.first) { run in
                        if let group = run.group {
                            Section(group) { choices(run.choices) }
                        } else {
                            choices(run.choices)
                        }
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
        .disabled(model.isRunning)
        .help("Choose the model and the effort")
        .accessibilityLabel(Text("Model and effort \(title)"))
    }

    private struct Run {
        var group: String?
        var choices: [ACPConfigChoice]
        var first: String { choices.first?.value ?? "" }
    }

    /// The choices in the order of the agent, split where the group changes.
    private static func runs(of choices: [ACPConfigChoice]) -> [Run] {
        var runs: [Run] = []
        for choice in choices {
            if let last = runs.last, last.group == choice.group {
                runs[runs.count - 1].choices.append(choice)
            } else {
                runs.append(Run(group: choice.group, choices: [choice]))
            }
        }
        return runs
    }

    private func choices(_ choices: [ACPConfigChoice]) -> some View {
        ForEach(choices) { choice in
            Text(verbatim: choice.name).tag(choice.value)
        }
    }
}
