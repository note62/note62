import CoreLocation
import SharedUI

/// The name of the place where the user is, for a new entry of a journal that records places (ADR 0015). The
/// coordinates go only to the service of Apple that returns the name; the app keeps just the name.
enum CurrentPlace {
    /// Asks for the permission of the system when it was not asked for yet. `nil`: not allowed, or the position or its
    /// name is not known. Reading ends with the task.
    static func name(locale: Locale) async -> String? {
        let permission = CLServiceSession(authorization: .whenInUse)
        defer { permission.invalidate() }
        guard let location = await location() else { return nil }
        // MapKit, which replaces this service, returns a street or a city, but not the part of the city.
        let places = try? await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: locale)
        guard let place = places?.first else { return nil }
        return JournalText.place(partOfCity: place.subLocality, city: place.locality ?? place.name)
    }

    private static func location() async -> CLLocation? {
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                let isDenied = update.authorizationDenied || update.authorizationDeniedGlobally
                if isDenied || update.authorizationRestricted || update.locationUnavailable { return nil }
                // The first position can be a rough one from the network; an approximate one is all the user allowed.
                if let location = update.location, update.accuracyLimited || location.horizontalAccuracy <= 500 {
                    return location
                }
            }
        } catch {}
        return nil
    }
}
