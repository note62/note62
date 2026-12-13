import AgentKit
import SharedUI
import SwiftUI

/// What the line under the composer shows on the left (docs/08, "Model a úsilí"): the model and the effort of the direct
/// API, those of an ACP agent when it announces them, or only the name of the agent when there is nothing to choose.
struct AgentModelBar: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        if model.offersModelChoice {
            AgentModelButton(model: model)
        } else if model.offersACPModelChoice, let title = model.acpModelTitle {
            AgentACPModelButton(model: model, title: title)
        } else if let name = model.acpModelTitle {
            Text(verbatim: name).chromeFont(11).foregroundStyle(chrome.muted).lineLimit(1)
                .padding(.horizontal, 2)
        }
    }
}

/// The look of the button with a model: the title and a chevron.
struct AgentModelChipLabel: View {
    let title: String
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title).chromeFont(11).foregroundStyle(chrome.muted).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                .foregroundStyle(chrome.faint).accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(chrome.background, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(chrome.border))
        .contentShape(RoundedRectangle(cornerRadius: 7))
    }
}

/// The button of an ACP agent: its popover lists the values of the model and of the effort as the agent announced them.
struct AgentACPModelButton: View {
    let model: AgentPanelModel
    let title: String
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            AgentModelChipLabel(title: title)
        }
        .buttonStyle(.plain)
        .disabled(model.isRunning)
        .help("Choose the model and the effort")
        .accessibilityLabel(Text("Model and effort \(title)"))
        .popover(isPresented: $open, arrowEdge: .top) {
            AgentACPModelPopover(model: model).solidPopover()
        }
    }
}

private struct AgentACPModelPopover: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        let sections = [model.acpModelOption, model.acpEffortOption].compactMap { $0 }.filter(\.isChoosable)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, option in
                if index > 0 { chrome.hairline.frame(height: 1).padding(.vertical, 6) }
                section(option)
            }
        }
        .padding(.vertical, 6)
        .frame(width: 240)
    }

    private func section(_ option: ACPConfigOption) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: option.name).chromeFont(11).foregroundStyle(chrome.muted)
                .padding(.horizontal, 10).padding(.bottom, 4)
            ForEach(option.choices) { choice in
                Button {
                    model.selectACPChoice(option: option.id, value: choice.value)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(chrome.accent)
                            .opacity(choice.value == option.currentValue ? 1 : 0)
                            .frame(width: 14)
                            .accessibilityHidden(true)
                        Text(verbatim: choice.name).chromeFont(12).foregroundStyle(chrome.text).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(choice.value == option.currentValue ? .isSelected : [])
            }
        }
    }
}
