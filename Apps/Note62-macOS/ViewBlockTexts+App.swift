import SharedUI
import ViewsKit

extension ViewBlockTexts {
    /// The words of the `view` blocks of the preview in the language of the app.
    static func localized() -> ViewBlockTexts {
        var texts = ViewBlockTexts()
        texts.noValue = String(localized: "No value")
        texts.total = String(localized: "Total")
        texts.stateOpen = String(localized: "Open")
        texts.stateInProgress = String(localized: "In Progress")
        texts.stateDone = String(localized: "Done")
        texts.stateCancelled = String(localized: "Cancelled")
        texts.statePostponed = String(localized: "Postponed")
        texts.definitionError = definitionErrorText
        texts.savedViewMissing = { String(localized: "There is no saved view “\($0)”.") }
        texts.savedViewUnreadable = { String(localized: "The saved view “\($0)” cannot be read.") }
        texts.evaluationFailed = { String(localized: "The view could not be evaluated: \($0)") }
        return texts
    }

    /// The explanation of an error of a `view` block, localized (the position is added by the session).
    static func definitionErrorText(_ kind: ViewDefinitionError.Kind) -> String {
        switch kind {
        case .malformedLine: String(localized: "expected `key: value`")
        case .unknownKey(let key): String(localized: "unknown key `\(key)`")
        case .keyNotAllowed(let key, let type): String(localized: "key `\(key)` is not valid for `type: \(type)`")
        case .duplicateKey(let key): String(localized: "duplicate key `\(key)`")
        case .emptyValue(let key): String(localized: "empty value of `\(key)`")
        case .invalidValue(let key, let reason): String(localized: "invalid value of `\(key)`: \(reason)")
        case .missingKey(let key): String(localized: "missing key `\(key)`")
        }
    }
}
