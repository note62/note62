import SharedUI
import UIKit

/// The question before typed text that cannot be written is discarded on a switch or a close of the vault (docs/09).
/// An alert of UIKit, presented over whatever the window shows: the switch may start under an open sheet.
@MainActor
enum LeaveQuestion {
    static func discards(_ notes: [String], in scene: UIWindowScene?) async -> Bool {
        guard let top = await presenter(in: scene) else { return false }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(
                title: LeaveText.title, message: LeaveText.message(notes), preferredStyle: .alert)
            alert.addAction(
                UIAlertAction(title: LeaveText.stay, style: .cancel) { _ in continuation.resume(returning: false) })
            alert.addAction(
                UIAlertAction(title: LeaveText.discard, style: .destructive) { _ in
                    continuation.resume(returning: true)
                })
            top.present(alert, animated: true)
            // Not presented (the window is going away): the vault stays.
            if alert.presentingViewController == nil { continuation.resume(returning: false) }
        }
    }

    /// The controller the alert can be presented from. A sheet that is going away (the one that started the switch)
    /// is waited for: UIKit presents nothing over it.
    private static func presenter(in scene: UIWindowScene?) async -> UIViewController? {
        for _ in 0..<100 {
            guard var top = scene?.keyWindow?.rootViewController else { return nil }
            while let shown = top.presentedViewController, !shown.isBeingDismissed { top = shown }
            if top.presentedViewController == nil { return top }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }
}
