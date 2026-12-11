import SharedUI
import TasksKit

extension TaskTexts {
    /// The words of the `tasks` blocks of a note in the language of the app (the package only has English ones).
    static var localized: TaskTexts {
        var texts = TaskTexts()
        texts.overdue = String(localized: "Overdue")
        texts.today = String(localized: "Today")
        texts.queryError = queryErrorText
        return texts
    }

    /// The explanation of an error of a `tasks` block, localized (the position is added by the session).
    private nonisolated static func queryErrorText(_ kind: TaskQueryError.Kind) -> String {
        switch kind {
        case .malformedLine: String(localized: "expected `key: value`")
        case .unknownKey(let key): String(localized: "unknown key `\(key)`")
        case .duplicateKey(let key): String(localized: "duplicate key `\(key)`")
        case .emptyValue(let key): String(localized: "empty value of `\(key)`")
        case .invalidValue(let key): String(localized: "invalid value of `\(key)`")
        case .missingView: String(localized: "missing key `view`")
        case .missingTag: String(localized: "`view: tag` needs a `tag` key")
        }
    }
}
