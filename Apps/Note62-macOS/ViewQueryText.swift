import Foundation
import SwiftUI
import ViewsKit

/// Texts of the view editor that are not literals in a view.
extension ViewText {
    static func title(of filterOperator: FilterOperator) -> Text {
        switch filterOperator {
        case .equals: Text("is")
        case .notEquals: Text("is not")
        case .less: Text("is less than")
        case .lessOrEqual: Text("is at most")
        case .greater: Text("is more than")
        case .greaterOrEqual: Text("is at least")
        case .contains: Text("contains")
        case .isEmpty: Text("is empty")
        case .isNotEmpty: Text("is not empty")
        case .withinLastDays: Text("in the last (days)")
        }
    }

    /// Why a definition is edited as text only.
    static func message(_ reason: TextOnlyReason) -> String {
        switch reason {
        case .comment:
            String(localized: "The text has comment lines (#), which the editor would remove.")
        case .columnTypes:
            String(localized: "A column has a type (for example price:number), which the editor cannot set.")
        case .totals:
            String(localized: "The table has totals, which the editor cannot set.")
        case .laneName:
            String(
                localized:
                    "A lane has an empty name, a comma or a space at its end in its name, which the editor cannot write."
            )
        case .notRoundTrippable:
            String(localized: "A name in the text would read differently when written by the editor.")
        }
    }
}
