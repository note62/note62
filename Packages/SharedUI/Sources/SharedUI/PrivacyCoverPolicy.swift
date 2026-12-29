import SwiftUI
import ThemeKit

/// When the app hides its screens in the app switcher (docs/16). The rule is deliberately plain: **while a vault is
/// open, every scene is covered as soon as it stops being active**, whatever the state of the locks. A rule tied to
/// "the notes are unlocked" misses the screens that show secrets while the session is locked, for example the recovery
/// key right after the first protection (which locks the session first) or a password being typed.
@MainActor
public final class PrivacyCoverPolicy {
    private var open: Set<ObjectIdentifier> = []

    public init() {}

    /// The background of the cover: white in every light theme, the background of the theme in a dark one. Always
    /// opaque, also for a user theme with a translucent background: nothing may show through.
    public static func background(_ theme: ActiveTheme) -> Color {
        theme.appearance == .dark ? ThemePalette(theme).areaBackground : .white
    }

    /// A vault was shown in a scene.
    public func register(_ session: VaultSession) { open.insert(ObjectIdentifier(session)) }

    /// The vault is not shown any more.
    public func unregister(_ session: VaultSession) { open.remove(ObjectIdentifier(session)) }

    /// Whether a scene that stops being active is covered.
    public var needsCover: Bool { !open.isEmpty }
}
