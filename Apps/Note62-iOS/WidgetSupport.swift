import SharedUI
import SwiftUI
import TasksKit
import VaultKit
import WidgetKit

/// The snapshot of the widget Today (docs/10): one writer for all windows and the background. Without an App Group
/// (an unsigned build, sharing switched off) there is no folder and nothing is written.
@MainActor
enum WidgetSnapshots {
    /// The appearance of the app, for the colors of the widget.
    static var appearance: AppearanceModel?

    static let shared = WidgetSnapshotWriter(
        folder: try? SharedContainer.url().get(),
        colors: {
            let model = appearance ?? AppearanceModel.forDevice()
            return colors(of: model)
        },
        reload: {
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.todayKind)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.habitsKind)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.lockScreenKind)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.quickKind)
        })

    static func colors(of model: AppearanceModel) -> (light: WidgetSnapshot.Colors, dark: WidgetSnapshot.Colors) {
        (
            WidgetSnapshot.Colors(ThemePalette(model.active(system: .light))),
            WidgetSnapshot.Colors(ThemePalette(model.active(system: .dark)))
        )
    }
}

/// Keeps the widget in step with the vault of the window on the screen.
private struct SceneWidgetSnapshot: ViewModifier {
    let model: AppModel
    let hasStarted: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppearanceModel.self) private var appearance

    /// Everything after which the widget may show something else.
    private struct Key: Equatable {
        var isActive: Bool
        var hasStarted: Bool
        var isWelcome: Bool
        var session: ObjectIdentifier?
        var isReady: Bool
        var indexRevision: Int?
        var dayRevision: Int?
        var counts: TaskViewCounts?
        var light: WidgetSnapshot.Colors
        var dark: WidgetSnapshot.Colors
    }

    private var key: Key {
        var isWelcome = false
        if case .welcome = model.phase { isWelcome = true }
        let session = model.session
        let colors = WidgetSnapshots.colors(of: appearance)
        return Key(
            isActive: scenePhase == .active, hasStarted: hasStarted, isWelcome: isWelcome,
            session: session.map(ObjectIdentifier.init),
            isReady: session.map { !$0.isLoading && $0.indexState == .ready } ?? false,
            indexRevision: session?.indexRevision, dayRevision: session?.dayRevision, counts: session?.taskCounts,
            light: colors.light, dark: colors.dark)
    }

    func body(content: Content) -> some View {
        content.task(id: key) {
            let key = key
            WidgetSnapshots.appearance = appearance
            guard key.isActive, key.hasStarted else { return }
            if let session = model.session {
                await WidgetSnapshots.shared.update(session: session)
            } else if key.isWelcome {
                await WidgetSnapshots.shared.update(session: nil)
            }
        }
    }
}

extension View {
    /// The widget Today shows the tasks of the vault in this window.
    func widgetSnapshot(for model: AppModel, hasStarted: Bool) -> some View {
        modifier(SceneWidgetSnapshot(model: model, hasStarted: hasStarted))
    }
}
