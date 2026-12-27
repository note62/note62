import Foundation

extension PreviewController {
    /// Clicks and scrolling: validated by `BridgeMessage`, line-bound ones also have to be about the current document.
    func deliverToDelegate(_ message: BridgeMessage) {
        switch message {
        case .toggleTask(let line, let stamp):
            if isCurrent(stamp) { delegate?.preview(self, toggleTaskAtLine: line) }
        case .toggleViewTask(let path, let line, let source, let stamp):
            if isCurrent(stamp) { delegate?.preview(self, toggleTaskInNote: path, line: line, source: source) }
        case .openViewBlock(let key, let stamp):
            if isCurrent(stamp) { delegate?.preview(self, openViewBlock: key) }
        case .editAt(let point, let stamp):
            if isCurrent(stamp) { delegate?.preview(self, editAt: point) }
        case .openNote(let path, let target, let fragment):
            delegate?.preview(self, openNote: path, target: target, fragment: fragment)
        case .openImage(let path, let occurrence):
            delegate?.preview(self, openImage: path, occurrence: occurrence)
        case .openNoteAtLine(let path, let line):
            delegate?.preview(self, openNote: path, atLine: line)
        case .openURL(let url):
            delegate?.preview(self, openURL: url)
        case .scrolled(let line):
            if Date() >= scrollSuppressedUntil {
                // The reader moved the page: a line queued for the next render is out of date.
                pendingScrollLine = nil
                delegate?.preview(self, didScrollToLine: line)
            }
        default:
            deliverTag(message)
        }
    }

    private func deliverTag(_ message: BridgeMessage) {
        if case .openTag(let name) = message { delegate?.preview(self, openTag: name) }
    }
}
