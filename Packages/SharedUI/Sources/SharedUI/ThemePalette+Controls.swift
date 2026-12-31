import SwiftUI
import ThemeKit

// The segmented control, the text fields, the dialogs and the small headings (docs/14). Each of them has the look it had
// before until a theme sets its token.

extension ThemePalette {
    /// The colors of a segmented control.
    public struct Segments: Equatable, Sendable {
        public let track: Color
        /// The names of the segments on the track, at rest and under the pointer.
        public let label: Color
        public let hoveredLabel: Color
        public let selected: Color
        public let selectedLabel: Color
    }

    /// The segmented control on this background. The labels are the ones of the part where they read on the colors of
    /// the theme, else black or white.
    public var segments: Segments {
        let track = resolved[.controlBG].composited(over: base)
        let ownTrack = resolved.sets(.controlBG)
        let ownSelected = resolved.sets(.controlSelectedBG)
        let selected = resolved[.controlSelectedBG].composited(over: track)
        func label(_ candidates: [RGBA], on ground: RGBA) -> Color {
            Self.resolveForeground(on: ground, candidates: candidates).color
        }
        return Segments(
            track: ownTrack ? track.color : control,
            label: ownTrack ? label([members.muted, members.text], on: track) : muted,
            hoveredLabel: ownTrack ? label([members.text], on: track) : text,
            selected: ownSelected ? selected.color : background,
            selectedLabel: ownSelected ? label([members.text], on: selected) : text)
    }

    /// The colors of a text field.
    public struct Field: Equatable, Sendable {
        public let fill: Color
        public let border: Color
        public let text: Color
        /// The scale of its radius, for ``SwiftUICore/View/formField()``, which has no palette.
        let corners: ThemeStyle.Corners
    }

    /// The text field on this background: the fill of the theme when the text of the part reads on it, else a tint of
    /// the text.
    public var field: Field {
        let fill = resolved[.fieldBG].composited(over: base)
        let reads = Contrast.ratio(foreground: members.text, background: fill, over: fill) >= Contrast.aaNormalText
        return Field(
            fill: resolved.sets(.fieldBG) && reads ? fill.color : control,
            border: resolved.sets(.fieldBorder) ? resolved[.fieldBorder].color : border, text: text,
            corners: style.corners)
    }

    /// The look of the fields that are the bordered ones of the system until the theme sets `field.*` (`formField()`).
    public var formField: Field? { resolved.sets(.fieldBG) || resolved.sets(.fieldBorder) ? field : nil }

    /// The color of a small heading (TASKS): the one of the theme where it reads, else the muted color of the part.
    public var sectionHeading: Color {
        guard resolved.sets(.sectionFG) else { return muted }
        let grounds = (paintsGradient ? gradientGrounds(of: .sidebar) : nil) ?? [base]
        let own = resolved[.sectionFG]
        return Self.worstRatio(own, on: grounds) >= Contrast.aaNormalText ? own.color : muted
    }

    /// The palette of a dialog, a popover, quick open and the settings: the page itself until the theme sets
    /// `dialog.bg`, then that color as ``background`` and ``chrome`` with the foregrounds that read on it. It is a page
    /// of its own: `scoped(to: .page)` inside a dialog stays the dialog.
    ///
    /// A color on which the text of the theme does not read is not used, so that a dialog never needs the native
    /// controls of the other appearance.
    /// - Parameter cards: ``chrome`` is a shade of the dialog that sets cards and a list on the left apart from it.
    public func onDialog(cards: Bool = false) -> ThemePalette {
        let page = scoped(to: .page)
        guard resolved.sets(.dialogBG) else { return page }
        let color = resolved[.dialogBG].composited(over: resolved[.background].withAlpha(1))
        guard Contrast.ratio(resolved[.text].composited(over: color), color) >= Contrast.aaNormalText else {
            return page
        }
        var palette = page.onSurface(.dialogBG)
        let shade = palette.members.text.withAlpha(0.04).composited(over: color)
        let reads = [palette.members.text, palette.members.muted, palette.members.dangerText].allSatisfy {
            Contrast.ratio($0.composited(over: shade), shade) >= Contrast.aaNormalText
        }
        palette.chrome = (cards && reads ? shade : color).color
        palette.origin = .itself
        return palette
    }
}

extension EnvironmentValues {
    /// The look of ``SwiftUICore/View/formField()``, set with the palette of a part; `nil` is the field of the system.
    @Entry public var formFieldLook: ThemePalette.Field?
}

extension View {
    /// The content of a sheet or a popover of the app: the palette of a dialog, whatever part presented it.
    public func onDialogPalette() -> some View {
        transformEnvironment(\.themePalette) { $0 = $0.onDialog() }
    }

    /// A text field of a form: the bordered field of the system until the theme sets `field.*`, then the field of the
    /// app in its colors. On the field itself, not on a form around several of them.
    public func formField() -> some View { modifier(FormField()) }
}

private struct FormField: ViewModifier {
    @Environment(\.formFieldLook) private var look

    func body(content: Content) -> some View {
        if let look {
            let shape = look.corners.rect(AppButtonStyle.radius)
            content
                .textFieldStyle(.plain)
                .foregroundStyle(look.text)
                .padding(.horizontal, 7)
                .frame(minHeight: AppButtonStyle.height)
                .background(shape.fill(look.fill))
                .overlay(shape.strokeBorder(look.border))
        } else {
            content.textFieldStyle(.roundedBorder)
        }
    }
}
