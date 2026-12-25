#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

@MainActor
private func makeController(
    _ provider: @escaping (LinkCompletionContext) -> (@Sendable () -> [LinkSuggestion])?
) -> (EditorController, EditorSession) {
    let session = EditorSession(text: "[[g", clock: ManualClock())
    session.deferredSuggestionProvider = provider
    let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
    controller.textView.setSelectedRange(NSRange(location: 3, length: 0))
    return (controller, session)
}

@MainActor
private func type(_ text: String, into controller: EditorController) {
    controller.textView.insertText(text, replacementRange: controller.textView.selectedRange())
}

@MainActor
private func wait(
    until condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    var met = condition()
    for _ in 0..<500 where !met {
        try await Task.sleep(for: .milliseconds(10))
        met = condition()
    }
    try #require(met, sourceLocation: sourceLocation)
}

private func row(_ name: String) -> LinkSuggestion {
    LinkSuggestion(kind: .note, title: name, insertText: name)
}

@MainActor @Suite struct DeferredSuggestionTests {
    @Test func theListComesWhenItIsReady() async throws {
        let (controller, _) = makeController { context in
            let query = context.query
            return { [row(query)] }
        }
        type("a", into: controller)
        try await wait { controller.popup?.model.suggestions == [row("ga")] }
    }

    /// The job of the older text ends after that of the newer one was started: its answer is dropped.
    @Test func anOutdatedAnswerIsNotShown() async throws {
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let (controller, _) = makeController { context in
            let query = context.query
            return {
                if query == "ga" {
                    started.signal()
                    Thread.sleep(forTimeInterval: 0.3)
                    finished.signal()
                }
                return [row(query)]
            }
        }
        type("a", into: controller)
        try await wait { started.wait(timeout: .now()) == .success }
        type("r", into: controller)
        try await wait { finished.wait(timeout: .now()) == .success }
        try await wait { controller.popup?.model.suggestions == [row("gar")] }
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.popup?.model.suggestions == [row("gar")])
    }

    @Test func escapeDismissesAListThatIsStillComputed() async throws {
        let (controller, _) = makeController { context in
            let query = context.query
            return {
                Thread.sleep(forTimeInterval: 0.2)
                return [row(query)]
            }
        }
        type("a", into: controller)
        try await wait { controller.pendingSuggestions != nil }
        let used = controller.textView(controller.textView, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(used)
        try await Task.sleep(for: .milliseconds(400))
        #expect(controller.popup == nil)
    }

    @Test func returnAcceptsTheListOfTheTypedText() async throws {
        let (controller, session) = makeController { context in
            let query = context.query
            return {
                if query == "gar" { Thread.sleep(forTimeInterval: 0.2) }
                return [row(query)]
            }
        }
        type("a", into: controller)
        try await wait { controller.popup?.model.suggestions == [row("ga")] }
        type("r", into: controller)
        try await wait { controller.pendingSuggestions?.context.query == "gar" }
        let used = controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(used)
        #expect(session.text == "[[gar]]")
    }
}
#endif
