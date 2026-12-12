import Foundation

/// A part of a definition that the visual editor of a view has no control for. A definition that holds one of
/// them is edited as text only, so that the editor never rewrites it without the part.
public enum TextOnlyReason: Sendable, Hashable, CaseIterable {
    /// A `#` comment line: the text of a definition keeps it, the parsed definition does not.
    case comment
    /// A column with a type (`price:number`).
    case columnTypes
    /// `totals:` of a table.
    case totals
    /// A lane of a board whose name the list of lanes of the editor cannot hold (empty, a comma, spaces at the ends).
    case laneName
    /// A definition whose text does not read back as itself (the editor could not write it faithfully).
    case notRoundTrippable
}

/// A filter operator without its operand, for a menu.
public enum FilterOperator: Sendable, Hashable, CaseIterable {
    case equals
    case notEquals
    case less
    case lessOrEqual
    case greater
    case greaterOrEqual
    case contains
    case isEmpty
    case isNotEmpty
    case withinLastDays

    /// Whether the operator has a value to type.
    public var hasOperand: Bool { self != .isEmpty && self != .isNotEmpty }
}

extension FilterCondition {
    public var filterOperator: FilterOperator {
        switch self {
        case .equals: .equals
        case .notEquals: .notEquals
        case .less: .less
        case .lessOrEqual: .lessOrEqual
        case .greater: .greater
        case .greaterOrEqual: .greaterOrEqual
        case .contains: .contains
        case .isEmpty: .isEmpty
        case .isNotEmpty: .isNotEmpty
        case .withinLastDays: .withinLastDays
        }
    }

    /// The value as text (the number of days for `withinLastDays`); empty for an operator without a value.
    public var operand: String {
        switch self {
        case .equals(let value), .notEquals(let value), .less(let value), .lessOrEqual(let value),
            .greater(let value), .greaterOrEqual(let value), .contains(let value):
            value
        case .isEmpty, .isNotEmpty: ""
        case .withinLastDays(let days): String(days)
        }
    }

    /// The condition of `filterOperator` and the text of its value; `nil` when `withinLastDays` is not given a
    /// whole number of days.
    public init?(_ filterOperator: FilterOperator, operand: String) {
        switch filterOperator {
        case .equals: self = .equals(operand)
        case .notEquals: self = .notEquals(operand)
        case .less: self = .less(operand)
        case .lessOrEqual: self = .lessOrEqual(operand)
        case .greater: self = .greater(operand)
        case .greaterOrEqual: self = .greaterOrEqual(operand)
        case .contains: self = .contains(operand)
        case .isEmpty: self = .isEmpty
        case .isNotEmpty: self = .isNotEmpty
        case .withinLastDays:
            guard let days = Int(operand.trimmingCharacters(in: .whitespaces)) else { return nil }
            self = .withinLastDays(days)
        }
    }
}

/// What the visual editor can do with the text of a definition (docs/18, docs/09). The text is the one source of
/// truth: the editor reads it into a ``ViewDefinition``, a change goes through ``commit(_:)`` back to text. The
/// controls work on a text only when it is written exactly as the editor writes it; any other writing is changed
/// only when the user asks (``otherWriting``), and a text with something the editor cannot hold is never opened.
public enum ViewQueryForm: Sendable, Hashable {
    /// The text is what the editor writes for this definition (``ViewDefinition/blockText``).
    case visual(ViewDefinition)
    /// The text is valid and the editor holds all of it, but it is written differently (key order, `Table`,
    /// `[folder:P]`, blank lines, `a zároveň`...). The editor would rewrite it with its first change, so it asks first.
    case otherWriting(ViewDefinition)
    /// The text is valid, but the editor would lose or rewrite a part of it; it stays text only.
    case textOnly(ViewDefinition, reasons: [TextOnlyReason])
    /// The text is not a valid definition.
    case invalid(ViewDefinitionError)

    public static func analyze(_ text: String) -> ViewQueryForm {
        switch ViewDefinition.parse(block: text) {
        case .failure(let error):
            return .invalid(error)
        case .success(let definition):
            var reasons = unrepresentable(in: definition)
            if hasComment(text) { reasons.insert(.comment, at: 0) }
            if !reasons.isEmpty { return .textOnly(definition, reasons: reasons) }
            return isEditorWriting(text, of: definition) ? .visual(definition) : .otherWriting(definition)
        }
    }

    /// Whether `text` is exactly what the editor writes for `definition`; the end of the text does not matter.
    static func isEditorWriting(_ text: String, of definition: ViewDefinition) -> Bool {
        var end = text.endIndex
        while end > text.startIndex, text[text.index(before: end)].isNewline { end = text.index(before: end) }
        // Byte by byte: `String ==` treats a text and its other Unicode normalization as equal.
        return text[..<end].utf8.elementsEqual(definition.blockText.utf8)
    }

    /// The parts of a definition the editor has no control for (a comment lives in the text only).
    public static func unrepresentable(in definition: ViewDefinition) -> [TextOnlyReason] {
        var reasons: [TextOnlyReason] = []
        switch definition.layout {
        case .table(let table):
            if table.columns.contains(where: { $0.type != nil }) { reasons.append(.columnTypes) }
            if !table.totals.isEmpty { reasons.append(.totals) }
        case .kanban(let board):
            if board.lanes.contains(where: {
                $0.isEmpty || $0.contains(",") || $0 != $0.trimmingCharacters(in: .whitespaces)
            }) {
                reasons.append(.laneName)
            }
        case .calendar:
            break
        }
        // A guard for what the parser may learn: no definition is known that reads back as another one (the random
        // definitions of `RoundTripTests` all do), so there is no test input for it, only the check itself.
        // A definition that does not read back as itself (the writing of a name is lost) would change when written.
        if (try? ViewDefinition.parse(block: definition.blockText).get()) != definition {
            reasons.append(.notRoundTrippable)
        }
        return reasons
    }

    /// Whether a line of the text is a comment: the first character that is not a space or a tab is `#` (as the
    /// parser reads the lines).
    public static func hasComment(_ text: String) -> Bool {
        text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).contains { line in
            line.unicodeScalars.first(where: { $0 != " " && $0 != "\t" }) == "#"
        }
    }

    /// The definition after a change of the editor, as the text writes it and reads it back: names of folders and
    /// tags are normalized there, and a change that makes the definition invalid (a board of notes without a
    /// property to group by) is refused with the error the parser gives.
    public static func commit(_ definition: ViewDefinition) -> Result<ViewDefinition, ViewDefinitionError> {
        ViewDefinition.parse(block: definition.blockText)
    }
}
