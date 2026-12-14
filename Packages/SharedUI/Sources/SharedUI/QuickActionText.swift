import Foundation
import IntelligenceKit

/// The words of the quick actions and of the on-device model (docs/17), in the language of the app. They are looked up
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

    /// Why the model of the device cannot be used.
    public static func reason(_ reason: OnDeviceUnavailableReason) -> String {
        switch reason {
        case .systemTooOld: String(localized: "AI on this device needs macOS 26 or later.")
        case .frameworkMissing:
            String(localized: "This build of Note62 was made without support for AI on this device.")
        case .deviceNotEligible: String(localized: "This Mac does not support Apple Intelligence.")
        case .appleIntelligenceNotEnabled:
            String(localized: "Apple Intelligence is turned off. Turn it on in System Settings.")
        case .modelNotReady:
            String(localized: "The Apple Intelligence model is still downloading. Try again in a while.")
        case .unknown: String(localized: "AI on this device is not available.")
        }
    }

    /// The line under the model of the device in the settings: why it cannot be used now, or `nil` when it can.
    public static func onDeviceStatus(_ availability: OnDeviceAvailability) -> String? {
        switch availability {
        case .available: nil
        case .unavailable(let why): reason(why)
        }
    }

    /// Why a quick action did not run on the device (the configured provider did the work).
    public static func fallback(_ fallback: QuickActionFallback) -> String {
        let why: String
        switch fallback {
        case .onDeviceUnavailable(let unavailable): why = reason(unavailable)
        case .languageNotSupported:
            why = String(localized: "The model on this device does not support the language of the app.")
        case .inputTooLong(let limit):
            why = String(localized: "The text is longer than the model on this device takes (\(limit) characters).")
        }
        return String(localized: "\(why) The provider from the settings is used instead.")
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
        case .languageNotSupported:
            String(
                localized:
                    """
                    The model on this device does not support the language of the app. \
                    Set up another provider.
                    """)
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

    public static func failure(_ error: OnDeviceError) -> String {
        switch error {
        case .unavailable(let why): reason(why)
        case .refused: String(localized: "The model on this device did not answer this request.")
        case .contextTooLarge: String(localized: "The text is too long for the model on this device.")
        case .malformedAnswer:
            String(localized: "The model on this device answered in a form that could not be read.")
        case .failed(let detail): String(localized: "The model on this device failed: \(detail)")
        }
    }

    /// The name of the on-device provider in the agent picker.
    public static var onDeviceName: String { String(localized: "Apple (on this device)") }
}
