import Foundation

#if canImport(FoundationModels)
import FoundationModels

/// The typed answer of "convert to tasks" (guided generation): the framework makes the model fill these fields, so
/// the answer is not text to be parsed. The fields are still untrusted and are checked by `GeneratedTasks`.
@available(macOS 26.0, iOS 26.0, *)
@Generable
struct GeneratedTaskList {
    @Guide(
        description: "The tasks in the text, in the order of the text. Do not invent tasks.",
        .maximumCount(GeneratedTasks.maxTasks))
    var tasks: [GeneratedTaskDraft]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct GeneratedTaskDraft {
    @Guide(description: "What to do, in the language of the text, in one short line.")
    var title: String

    @Guide(description: "The due date as YYYY-MM-DD when the text gives one, otherwise an empty string.")
    var due: String

    @Guide(
        description: "The priority, only when the text says it is important or unimportant.",
        .anyOf(["", "high", "medium", "low"]))
    var priority: String

    @Guide(description: "Tags that the text names with a hash (without the hash), otherwise none.", .maximumCount(5))
    var tags: [String]
}

@available(macOS 26.0, iOS 26.0, *)
extension FoundationOnDeviceModel {
    func generateTasks(instructions: String, prompt: String) async throws -> [GeneratedTask]? {
        do {
            // A session per request, as `respond` does.
            let session = LanguageModelSession(model: .default, instructions: instructions)
            let response = try await session.respond(to: prompt, generating: GeneratedTaskList.self)
            return response.content.tasks.map {
                GeneratedTask(title: $0.title, due: $0.due, priority: $0.priority, tags: $0.tags)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.map(error)
        }
    }
}
#endif
