import Foundation
import WebKit

extension PreviewControllerDelegate {
    public func preview(_ preview: PreviewController, detailsOf task: PreviewTaskTarget) -> PreviewTaskDetails? { nil }
    public func preview(_ preview: PreviewController, change: PreviewTaskChange, of task: PreviewTaskTarget) {}
    public func preview(_ preview: PreviewController, editRecurrenceOf task: PreviewTaskTarget, at point: CGPoint) {}
}

extension PreviewController {
    /// Asks the host what the task under the pointer has (to check the current choices), then shows the menu.
    func presentContextMenu(for context: PreviewMenuContext, stamp: DocumentStamp) {
        var shown = context
        shown.task?.details = context.task.flatMap { delegate?.preview(self, detailsOf: $0.target) }
        showContextMenu(for: shown, stamp: stamp)
    }

    /// The web view of the preview. On the Mac the page is told to ask for the menu of the app; on iOS the system
    /// menu stays.
    static func makeWebView(_ configuration: WKWebViewConfiguration) -> WKWebView {
        #if os(macOS)
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: "window.note62NativeMenu = true;", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        return PreviewWebView(frame: .zero, configuration: configuration)
        #else
        let webView = WKWebView(frame: .zero, configuration: configuration)
        // The find panel of the system searches the preview (⌘F when the page has the keyboard).
        webView.isFindInteractionEnabled = true
        return webView
        #endif
    }
}

#if os(macOS)
import AppKit

/// The web view of the preview. The page opens the menu of the app itself (`PreviewController.showContextMenu`);
/// this is what remains for the places the page does not see (a frame inside it): the system menu without the
/// items that make no sense in the app.
final class PreviewWebView: WKWebView {
    /// The identifiers WebKit gives to its items (`WKMenuItemIdentifier…`) that the app does not offer.
    static let unwantedItems: Set<String> = [
        "WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
        "WKMenuItemIdentifierInspectElement", "WKMenuItemIdentifierOpenFrameInNewWindow",
        "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierDownloadLinkedFile",
        "WKMenuItemIdentifierDownloadImage", "WKMenuItemIdentifierOpenImageInNewWindow",
    ]

    /// An exporter prints the page (``ExportWindow``); set before the print and never taken back.
    nonisolated(unsafe) var isPrinting = false
    #if DEBUG
    /// How many times a print wanted to draw the view on the main thread (for tests).
    nonisolated(unsafe) private(set) var skippedDraws = 0
    #endif

    /// `WKPrintingView` calls this on the thread that prints too.
    nonisolated override func displayIfNeeded() {
        guard !isPrinting, Thread.isMainThread else {
            #if DEBUG
            if Thread.isMainThread { skippedDraws += 1 }
            #endif
            return
        }
        MainActor.assumeIsolated { super.displayIfNeeded() }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items where Self.unwantedItems.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
    }
}

/// A menu item that runs a closure.
private final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}

extension PreviewController {
    /// Shows the menu of the app at the pointer (docs/04, "Kontextové menu"). `stamp` is the document the page
    /// described: a command that is bound to its lines is dropped when the note changed while the menu was open.
    func showContextMenu(for context: PreviewMenuContext, stamp: DocumentStamp) {
        guard let window = webView.window else { return }
        let point = webView.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in PreviewMenu.items(for: context) {
            if let entry = menuItem(for: item, context: context, stamp: stamp, at: point) { menu.addItem(entry) }
        }
        menu.popUp(positioning: nil, at: point, in: webView)
    }

    private func menuItem(
        for item: PreviewMenuItem, context: PreviewMenuContext, stamp: DocumentStamp, at point: CGPoint
    ) -> NSMenuItem? {
        func entry(_ key: String, _ action: @escaping () -> Void) -> NSMenuItem {
            ActionMenuItem(title: Self.menuTitle(key), handler: action)
        }
        switch item {
        case .separator:
            return .separator()
        case .taskState(let state, let isChecked):
            guard let target = context.task?.target else { return nil }
            let entry = entry("menu.task.\(state.rawValue)") { [weak self] in
                guard let self, self.isCurrent(stamp) else { return }
                self.delegate?.preview(self, setTask: state, of: target)
            }
            entry.state = isChecked ? .on : .off
            return entry
        case .taskSubmenu(let submenu, let choices):
            guard let target = context.task?.target else { return nil }
            return taskSubmenuItem(submenu, choices: choices, target: target, stamp: stamp, at: point)
        case .openLink, .copyLink:
            guard let link = context.link else { return nil }
            if item == .openLink { return entry("menu.openLink") { [weak self] in self?.open(link) } }
            return entry("menu.copyLink") { Self.copy(text: link.copyText) }
        case .copyImage, .copySelection:
            return copyItem(item, context: context)
        case .copyMarkdown:
            let copy = entry("menu.copyMarkdown") { [weak self] in
                guard let self, self.isCurrent(stamp) else { return }
                self.copySelectionAsMarkdown()
            }
            copy.keyEquivalent = "c"
            copy.keyEquivalentModifierMask = [.command, .shift]
            return copy
        case .editNote:
            return entry("menu.editNote") { [weak self] in self?.editNote(context, stamp: stamp) }
        case .editSelection:
            return entry("menu.editSelection") { [weak self] in self?.editSelection(context, stamp: stamp) }
        }
    }

    /// A submenu of a task: the current choice is checked. "Custom…" and the checked entry of a repeat written by
    /// hand open the recurrence editor at the pointer (`point`, in the web view).
    private func taskSubmenuItem(
        _ submenu: PreviewTaskSubmenu, choices: [PreviewTaskChoice], target: PreviewTaskTarget, stamp: DocumentStamp,
        at point: CGPoint
    ) -> NSMenuItem {
        let parent = NSMenuItem(title: Self.menuTitle("menu.task.\(submenu.rawValue)"), action: nil, keyEquivalent: "")
        let children = NSMenu()
        children.autoenablesItems = false
        for (index, choice) in choices.enumerated() {
            let title = choice.customTitle ?? Self.menuTitle(Self.titleKey(of: choice.change))
            let entry = ActionMenuItem(title: title) { [weak self] in
                guard let self, self.isCurrent(stamp) else { return }
                if choice.change == .recurrence(.custom) {
                    self.delegate?.preview(self, editRecurrenceOf: target, at: point)
                } else {
                    self.delegate?.preview(self, change: choice.change, of: target)
                }
            }
            entry.state = choice.isCurrent ? .on : .off
            children.addItem(entry)
            let next = choices.indices.contains(index + 1) ? choices[index + 1].change : nil
            if PreviewMenu.endsGroup(choice.change, before: next) { children.addItem(.separator()) }
        }
        parent.submenu = children
        return parent
    }

    /// The key in `Localizable.strings` of the title of a choice.
    nonisolated static func titleKey(of change: PreviewTaskChange) -> String {
        switch change {
        case .priority(let value): "menu.task.priority.\(value.rawValue)"
        case .recurrence(let value): "menu.task.recurrence.\(value.rawValue)"
        case .due(let value): "menu.task.due.\(value.rawValue)"
        }
    }

    private func copyItem(_ item: PreviewMenuItem, context: PreviewMenuContext) -> NSMenuItem? {
        if item == .copyImage {
            guard let url = context.image else { return nil }
            return ActionMenuItem(title: Self.menuTitle("menu.copyImage")) { [weak self] in
                Task { [weak self] in await self?.copyImage(from: url) }
            }
        }
        return ActionMenuItem(title: Self.menuTitle("menu.copy")) { [weak self] in
            guard let webView = self?.webView else { return }
            NSApp.sendAction(#selector(NSText.copy(_:)), to: webView, from: nil)
        }
    }

    /// Switches to the editor at the block under the pointer; off any block (the gap around the page) at the line
    /// where the preview is scrolled to.
    private func editNote(_ context: PreviewMenuContext, stamp: DocumentStamp) {
        guard isCurrent(stamp) else { return }
        Task { [weak self] in
            var line = context.line
            if line == nil { line = await self?.firstVisibleLine().map { Int($0) } }
            guard let self, self.isCurrent(stamp) else { return }
            self.delegate?.preview(self, editLine: line ?? 0)
        }
    }

    /// Switches to the editor with the source of the selection selected; when the page has not told which lines it
    /// is (it is rendering again), like "Edit Note".
    private func editSelection(_ context: PreviewMenuContext, stamp: DocumentStamp) {
        guard isCurrent(stamp) else { return }
        if let lines = selectedLines {
            delegate?.preview(self, editLines: lines)
        } else {
            editNote(context, stamp: stamp)
        }
    }

    private func open(_ link: PreviewMenuLink) {
        switch link {
        case .web(let url):
            delegate?.preview(self, openURL: url)
        case .note(let path, let target, let fragment, let atLine):
            if let path, let atLine {
                delegate?.preview(self, openNote: path, atLine: atLine)
            } else {
                delegate?.preview(self, openNote: path, target: target, fragment: fragment)
            }
        }
    }

    private static func copy(text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Puts the image on the pasteboard: a file of the vault is read through the same rules as the page's own
    /// request (`PreviewSchemeHandler.resolve`), a remote one only when the preview may show remote images.
    private func copyImage(from url: URL) async {
        var image: NSImage?
        if url.scheme == PreviewSchemeHandler.scheme {
            let resolution = PreviewSchemeHandler.resolve(
                url: url, appRoot: schemeHandler.appRoot, vaultRoot: vaultRoot)
            if case .file(let file) = resolution { image = NSImage(contentsOf: file) }
        } else if allowsRemoteImages, let (data, _) = try? await URLSession.shared.data(from: url) {
            image = NSImage(data: data)
        }
        guard let image else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    private static func menuTitle(_ key: String) -> String {
        NSLocalizedString(key, bundle: .module, comment: "Item of the context menu of the note preview")
    }
}
#else
extension PreviewController {
    /// iOS keeps the system menu of the web view: the page never asks for the menu of the app.
    func showContextMenu(for context: PreviewMenuContext, stamp: DocumentStamp) {}
}
#endif
