import SwiftUI
import UIKit
import VaultKit

/// The principal class of the Share extension (`NSExtensionPrincipalClass`): hosts ``ShareView`` and ends the request.
final class ShareViewController: UIViewController {
    private var model: ShareModel?
    private var loading: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(acceptsText: true) { [weak self] saved in self?.finish(saved: saved) }
        self.model = model
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        loading = Task { @MainActor in
            let mailbox = ShareClipMailbox.shared()
            if let mailbox, let files = await SharedFiles.load(from: items, into: mailbox) {
                model.take(files.staging, leftOut: files.leftOut, failure: files.failure)
            }
            if Task.isCancelled { return }
            model.apply(await SharedContent.load(from: items, skipping: SharedFiles.isFile))
        }
    }

    private func finish(saved: Bool) {
        loading?.cancel()
        if saved {
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }
    }
}
