import AppKit
import SwiftUI

/// The principal class of the Share extension (`NSExtensionPrincipalClass`): hosts ``ShareView`` and ends the request.
final class ShareViewController: NSViewController {
    private var model: ShareModel?

    override func loadView() {
        let model = ShareModel { [weak self] saved in self?.finish(saved: saved) }
        self.model = model
        let host = NSHostingView(rootView: ShareView(model: model))
        host.setFrameSize(host.fittingSize)
        view = host
        preferredContentSize = host.fittingSize
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        Task { @MainActor in model.apply(await SharedContent.load(from: items)) }
    }

    private func finish(saved: Bool) {
        if saved {
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }
    }
}
