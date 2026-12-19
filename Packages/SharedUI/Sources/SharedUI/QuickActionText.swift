import Foundation
import IntelligenceKit

/// The words of the quick actions (docs/17), in the language of the app. They are looked up
/// in the string catalog of the app, like the other texts of `SharedUI`.
public enum QuickActionText {
    /// The name of an action in a menu.
    public static func name(_ action: QuickAction) -> String {
        switch action {
        case .summarize: String(localized: "Summarize")
        case .translate: String(localized: "Translate")
        case .fixSpelling: String(localized: "Fix Spelling")
        case .convertToTasks: String(localized: "Convert to Tasks")
        case .explain: String(localized: "Explain")
        case .suggestTags: String(localized: "Suggest Tags")
        case .suggestTitle: String(localized: "Suggest Title")
        }
    }

    /// The action on its target, as the palette lists it and as the panel shows what was asked.
    public static func title(_ action: QuickAction, _ target: QuickActionTarget) -> String {
        switch (action, target) {
        case (.summarize, .selection): String(localized: "Summarize Selection")
        case (.summarize, .note): String(localized: "Summarize Note")
        case (.translate, .selection): String(localized: "Translate Selection")
        case (.translate, .note): String(localized: "Translate Note")
        case (.fixSpelling, .selection): String(localized: "Fix Spelling of Selection")
        case (.fixSpelling, .note): String(localized: "Fix Spelling of Note")
        case (.convertToTasks, .selection): String(localized: "Convert Selection to Tasks")
        case (.convertToTasks, .note): String(localized: "Convert Note to Tasks")
        case (.explain, .selection): String(localized: "Explain Selection")
        case (.explain, .note): String(localized: "Explain Note")
        // Tags and a title are those of the whole note; the selection has no such action, the words are the same.
        case (.suggestTags, _): String(localized: "Suggest Tags for Note")
        case (.suggestTitle, _): String(localized: "Suggest Title for Note")
        }
    }

    /// What the panel says after a title was suggested (the rename dialog asks before anything is renamed).
    public static func titleSuggested(_ name: String) -> String {
        String(localized: "Suggested title: “\(name)”. Confirm the rename in the dialog.")
    }

    /// What the panel says when a title was suggested and the note cannot be renamed now (locked, not in the tree).
    public static func titleNotRenamable(_ name: String) -> String {
        String(localized: "Suggested title: “\(name)”. The note cannot be renamed from here now.")
    }

    public static func failure(_ error: QuickActionError) -> String {
        switch error {
        case .emptyAnswer: String(localized: "The model returned nothing. Try again, or select other text.")
        case .noChange: String(localized: "The result is the same as the note, so there is nothing to propose.")
        case .selectionNotFound:
            String(localized: "The selected text is not in the saved note. Select it again.")
        case .selectionAmbiguous:
            String(localized: "The selected text occurs more than once in the note. Select a longer passage.")
        case .inputTooLong(let limit): String(localized: "The text is too long (more than \(limit) characters).")
        case .outputTooLong:
            String(
                localized:
                    """
                    The answer was cut off because the text is too long for the provider. \
                    Select a shorter passage.
                    """)
        case .noProvider:
            String(localized: "No provider is set up for the quick actions. Set one up in the settings.")
        case .refused: String(localized: "The model did not answer this request.")
        case .unsupportedScope: String(localized: "This action works on a whole note, not on a selection.")
        case .noNewTags: String(localized: "The model did not suggest any new tag that this note can have.")
        case .frontmatterNotEditable:
            String(
                localized:
                    """
                    The properties at the top of the note cannot be extended with tags safely. \
                    Add the tags by hand.
                    """)
        case .titleTaken: String(localized: "Every variation of the suggested title is taken by another note.")
        }
    }
}
