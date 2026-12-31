#if os(macOS)
import IconKitUI
import SwiftUI
import ThemeKit

/// The red badge at the end of the tab bar and its popover (docs/23, #1051). Nothing is drawn while no reminder is
/// due. Closing the popover in any way is the same as "Later".
public struct SupportBadge: View {
    private let model: SupportModel
    private let palette: ThemePalette
    /// The colors of the popover, which does not lie on the bar.
    private let panelPalette: ThemePalette
    @State private var isOpen = false

    public init(model: SupportModel, palette: ThemePalette, panelPalette: ThemePalette) {
        self.model = model
        self.palette = palette
        self.panelPalette = panelPalette
    }

    public var body: some View {
        if model.isPrompting {
            Button {
                isOpen = true
            } label: {
                HStack(spacing: 5) {
                    AppIconView(.heart, size: 12)
                    Text("Contribute to Development")
                }
            }
            .buttonStyle(AppButtonStyle(.primary, colors: SupportBadgeColors.button(palette)))
            .fixedSize()
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                SupportPrompt(model: model, palette: panelPalette.onDialog()) { isOpen = false }
            }
            .onChange(of: isOpen) { if !isOpen { model.later() } }
        }
    }
}

/// The colors of the badge, the same in every theme and mode like the overdue badge. The label reads on the fill at
/// more than 4.5 : 1.
enum SupportBadgeColors {
    static let fill = RGBA(red8: 0xC8, green8: 0x32, blue8: 0x28)
    static let text = RGBA.white

    static func button(_ palette: ThemePalette) -> AppButtonColors {
        var colors = AppButtonColors(palette)
        colors.accentFill = fill.color
        colors.onAccentFill = text.color
        return colors
    }
}

/// The popover of the badge: one sentence and the three choices.
struct SupportPrompt: View {
    let model: SupportModel
    let palette: ThemePalette
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AppIconView(.heart, size: 15).foregroundStyle(palette.danger)
                Text("Support Note62").font(palette.font(13, .semibold)).foregroundStyle(palette.text)
                Spacer(minLength: 0)
                Button(action: close) {
                    AppIconView(.close, size: 12).frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.muted)
                .help("Close")
                .accessibilityLabel(Text("Close"))
            }
            SupportSentence(palette: palette)
            HStack(spacing: 8) {
                Button("Don't Show Again") {
                    model.setReminders(false)
                    close()
                }
                .buttonStyle(AppButtonStyle(.text, palette: palette))
                Spacer(minLength: 0)
                Button("Later", action: close)
                    .buttonStyle(AppButtonStyle(.secondary, palette: palette))
                    .keyboardShortcut(.cancelAction)
                Button("Support Development") {
                    model.support()
                    close()
                }
                .buttonStyle(AppButtonStyle(.primary, palette: palette))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding([.horizontal, .bottom], 16)
        .padding(.top, 8)
        .frame(width: 380)
        .background(palette.chrome)
    }
}

private struct SupportSentence: View {
    let palette: ThemePalette

    var body: some View {
        Text(
            "Note62 is free and a contribution is voluntary. It helps pay for the development and unlocks nothing."
        )
        .font(palette.font(12, .regular))
        .foregroundStyle(palette.text)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The button that opens the page, in the About window and in Settings. It is there also with the reminders off.
public struct SupportButton: View {
    private let model: SupportModel
    private let palette: ThemePalette

    public init(model: SupportModel, palette: ThemePalette) {
        self.model = model
        self.palette = palette
    }

    public var body: some View {
        Button {
            model.support()
        } label: {
            HStack(spacing: 6) {
                AppIconView(.heart, size: 14)
                Text("Support Development")
            }
        }
        .buttonStyle(AppButtonStyle(.secondary, palette: palette))
    }
}

/// The part of the About window: the button and, after the page was opened, a thank-you.
public struct SupportAboutPart: View {
    private let model: SupportModel
    private let palette: ThemePalette

    public init(model: SupportModel, palette: ThemePalette) {
        self.model = model
        self.palette = palette
    }

    public var body: some View {
        VStack(spacing: 10) {
            if model.isThanking {
                Text("Thank you for wanting to support Note62.")
                    .font(palette.font(12, .medium))
                    .foregroundStyle(palette.text)
            }
            SupportButton(model: model, palette: palette)
        }
    }
}

/// The sections of Settings › Support: the page and the reminder.
public struct SupportSettingsSections: View {
    private let model: SupportModel
    private let palette: ThemePalette

    public init(model: SupportModel, palette: ThemePalette) {
        self.model = model
        self.palette = palette
    }

    public var body: some View {
        Section {
            SupportSentence(palette: palette)
            VStack(alignment: .leading, spacing: 6) {
                SupportButton(model: model, palette: palette)
                hint(
                    Text(
                        """
                        Opens the website in your browser and turns the reminder off. Note62 does not learn whether \
                        you contributed.
                        """))
            }
        } header: {
            Text("Contribution")
        }
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(
                    "Remind me that I can contribute",
                    isOn: Binding(get: { model.remindersEnabled }, set: { model.setReminders($0) }))
                if let next = model.nextPossibleReminder {
                    let day = next.formatted(date: .long, time: .omitted)
                    hint(Text("The next reminder can appear on \(day) at the earliest."))
                } else {
                    hint(Text("The reminder is off. It stays off until you turn it on here."))
                }
            }
        } header: {
            Text("Reminder")
        }
    }

    private func hint(_ text: Text) -> some View {
        text.font(.caption).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
    }
}
#endif
