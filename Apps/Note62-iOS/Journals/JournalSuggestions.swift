import SharedUI
import SwiftUI

#if canImport(JournalingSuggestions)
import HealthKit
import JournalingSuggestions
#endif

/// The Journaling Suggestions of the system (ADR 0015): the user picks in a window of the system and the app gets only
/// what was picked. The simulator does not have them.
enum JournalSuggestions {
    /// Without the entitlement the window is never shown and nothing tells the app so; the build says whether it is
    /// signed with it (`NOTE62_IOS_JOURNAL_SUGGESTIONS`, docs/11).
    static let isAvailable: Bool = {
        #if canImport(JournalingSuggestions)
        let value = Bundle.main.object(forInfoDictionaryKey: "Note62JournalSuggestions") as? String
        return value == "YES" && !ProcessInfo.processInfo.isiOSAppOnMac
        #else
        return false
        #endif
    }()
}

extension View {
    /// The window with the suggestions; `picked` gets what the user chose, read into memory.
    @ViewBuilder func journalSuggestions(
        isPresented: Binding<Bool>, picked: @escaping @MainActor (JournalSuggestion) -> Void
    ) -> some View {
        #if canImport(JournalingSuggestions)
        journalingSuggestionsPicker(isPresented: isPresented) { @Sendable suggestion in
            // Read off the main actor: the suggestion of the system may not be handed from one to the other.
            await picked(JournalSuggestion(reading: suggestion))
        }
        #else
        self
        #endif
    }
}

#if canImport(JournalingSuggestions)
extension JournalSuggestion {
    /// Photos, workouts and places; anything else goes in by the title of the suggestion. A picture is asked for as an
    /// image, not as a file, and encoded again, so the position in its metadata does not get into the note.
    fileprivate init(reading suggestion: JournalingSuggestion) async {
        self.init(title: suggestion.title)
        for item in suggestion.items {
            let isPhoto = item.hasContent(ofType: JournalingSuggestion.Photo.self)
            if isPhoto || item.hasContent(ofType: JournalingSuggestion.LivePhoto.self) {
                let image = try? await item.content(forType: UIImage.self)
                if let image, let data = await JPEG.encode([image], quality: 0.9)?.first {
                    photos.append(JournalPhoto(data: data, fileExtension: "jpg"))
                } else {
                    hasUnreadablePhoto = true
                }
            }
            if let workout = try? await item.content(forType: JournalingSuggestion.Workout.self) {
                activities.append(Self.text(of: workout))
            } else if let group = try? await item.content(forType: JournalingSuggestion.WorkoutGroup.self) {
                activities += group.workouts.map(Self.text)
            } else if let motion = try? await item.content(forType: JournalingSuggestion.MotionActivity.self) {
                activities.append(String(localized: "\(motion.steps) steps"))
            }
            if let location = try? await item.content(forType: JournalingSuggestion.Location.self) {
                places += Self.name(of: location)
            } else if let group = try? await item.content(forType: JournalingSuggestion.LocationGroup.self) {
                places += group.locations.flatMap(Self.name)
            }
        }
    }

    private static func text(of workout: JournalingSuggestion.Workout) -> String {
        let name = workout.details?.localizedName ?? String(localized: "Workout")
        guard let meters = workout.details?.distance?.doubleValue(for: .meter()), meters > 0 else { return name }
        let distance = Measurement(value: meters, unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .road))
        return "\(name), \(distance)"
    }

    /// The name only, never the coordinates.
    private static func name(of location: JournalingSuggestion.Location) -> [String] {
        (location.place ?? location.city).map { [$0] } ?? []
    }
}
#endif
