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
        }
    }
}

/// The look of the button with a model: the title and a chevron.
struct AgentModelChipLabel: View {
    let title: String
    @Environment(\.chrome) private var frameChrome

    /// The card draws its own background: it has the general palette, not the one of the part it lies in.
    private var chrome: ChromePalette { frameChrome.scoped(to: .page) }

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title).chromeFont(11).foregroundStyle(chrome.muted).lineLimit(1)
            AppIconView(.chevronDown, size: 9)
                .foregroundStyle(chrome.faint).accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .pageSurface(in: RoundedRectangle(cornerRadius: 7))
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
        .popover(isPresented: $open, arrowEdge: .bottom) {
            AgentACPModelPopover(model: model).solidPopover()
        }
    }
}

private struct AgentACPModelPopover: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        let sections = model.acpChoiceOptions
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
            ForEach(Array(option.choices.enumerated()), id: \.element.id) { index, choice in
                // A group the agent made is a small heading of its own.
                if let group = choice.group, index == 0 || option.choices[index - 1].group != group {
                    Text(verbatim: group).chromeFont(10).foregroundStyle(chrome.faint)
                        .padding(.horizontal, 10).padding(.top, 4)
                }
                Button {
                    model.selectACPChoice(option: option.id, value: choice.value)
                } label: {
                    HStack(spacing: 8) {
                        AppIconView(.check, size: 11)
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
                .help(choice.detail ?? "")
                .accessibilityAddTraits(choice.value == option.currentValue ? .isSelected : [])
            }
        }
    }
}
