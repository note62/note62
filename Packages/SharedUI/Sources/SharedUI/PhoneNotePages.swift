import EditorKit
import Observation

// Notes, Today and Home of the phone are one place with two screens beside each other: the lists of Notes, and the open
// note or view (docs/09, "Three screens"). Both are alive, so what belongs to a visible note follows the screen in front.

extension AppPlace {
    /// The place whose screens show this one: Today and Home are a note with the lists of Notes on its left.
    public var screen: AppPlace {
        switch self {
        case .today, .home: .notes
        default: self
        }
    }
}

extension PhonePagesModel {
    /// Brings the screen that `place` shows. Notes remembers in `showsNote` whether it was left at its note; Today and
    /// Home are always a note, also before it is opened. Without anything open Notes stays at its list.
    public func follow(_ place: AppPlace, showsNote: Bool, hasNote: Bool, animated: Bool) {
        guard place.screen == .notes else { return }
        let isNotes = place == .notes
        hasContent = !isNotes || hasNote
        show(isNotes && !showsNote ? .list : .content, animated: animated)
    }

    /// The place after the screen in front changed: the lists beside Today and Home are those of Notes.
    public func place(after place: AppPlace) -> AppPlace {
        front == .list ? place.screen : place
    }
}

/// Which places of the phone have a note in front: the note column says when it comes and goes.
@MainActor
@Observable
public final class PhoneNoteScreens {
    private var shown: [AppPlace: Int] = [:]

    public init() {}

    public func showsNote(in place: AppPlace) -> Bool { shown[place.screen, default: 0] > 0 }

    fileprivate func change(_ place: AppPlace, by step: Int) { shown[place.screen, default: 0] += step }
}

/// One note column: whether it is in front, and what has to happen when it comes and goes. The iPad has no `screens`.
@MainActor
public final class NoteFront {
    private var place: AppPlace?
    private var isInFront = false

    public init() {}

    public func came(in place: AppPlace?, of screens: PhoneNoteScreens?) {
        guard !isInFront else { return }
        isInFront = true
        self.place = place
        if let place { screens?.change(place, by: 1) }
    }

    /// The note is behind another screen or gone: nothing typed is lost. The text is written before the place stops
    /// showing the note, which may close its journal.
    public func left(_ note: OpenNote?, of screens: PhoneNoteScreens?) {
        guard isInFront else { return }
        isInFront = false
        note?.saveNow()
        if let place { screens?.change(place, by: -1) }
    }
}

extension EditorConfiguration {
    /// The editor is mounted but something else is in front: no keyboard gets in, whoever gives it, and the app's own
    /// edits still do. A note that is read-only for real stays so.
    public var covered: EditorConfiguration {
        var result = self
        result.isHidden = isHidden || isEditable
        result.isEditable = false
        return result
    }
}
