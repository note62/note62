import IconKit
import Observation
import SwiftUI

/// The lines of the icons of the whole app. The windows set them from the theme they show; views that draw an icon follow
/// a change by themselves. It is no value of the environment, because the icon of a `Label` has to be a plain `Image`
/// (a menu ignores a custom view) and views of AppKit and UIKit draw icons, too.
@MainActor
@Observable
public final class CurrentIconLines {
    public static let shared = CurrentIconLines()
    public private(set) var lines = IconLines.standard

    public func set(_ lines: IconLines) {
        if self.lines != lines { self.lines = lines }
    }
}

extension EnvironmentValues {
    /// The lines of the icons of `AppIconView` where they are not those of the app: a widget (it has no theme, only the
    /// snapshot of the app) and pictures in tests.
    @Entry public var iconLines: IconLines?
}
