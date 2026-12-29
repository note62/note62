import Foundation

// "Remove the location from photos" (Settings › Attachments) is a setting of the vault on this device, like
// "Show attachment folders in the tree".

extension VaultSession {
    /// The key of the setting for the vault `id`. It says what is not the default, so a missing value means that the
    /// location is removed.
    static func keepsPhotoLocationKey(vault id: UUID) -> String { "keepsPhotoLocation.\(id.uuidString)" }

    /// Whether a photo put into the vault loses the place where it was taken (docs/05); on until the person turns it
    /// off. Read at every photo, so every window of the vault follows a change at once.
    public var removesPhotoLocation: Bool {
        get {
            access(keyPath: \.removesPhotoLocation)
            return !(preferences?.bool(forKey: Self.keepsPhotoLocationKey(vault: vault.id)) ?? false)
        }
        set {
            withMutation(keyPath: \.removesPhotoLocation) {
                preferences?.set(!newValue, forKey: Self.keepsPhotoLocationKey(vault: vault.id))
            }
            // The settings of the other windows of the vault show the new value too.
            for other in Self.attachmentFolderSessions.allObjects
            where other !== self && other.vault.id == vault.id && other.preferences === preferences {
                other.withMutation(keyPath: \.removesPhotoLocation) {}
            }
        }
    }

    /// `data` as it goes into the vault: a photo without its location, unless the setting is off. `nil` when the
    /// location cannot be removed; ``attachmentFailure`` then says so, and nothing may be stored.
    func withoutPhotoLocation(_ data: Data, name: String) -> Data? {
        guard removesPhotoLocation else { return data }
        do {
            return try PhotoLocation.removed(from: data)
        } catch {
            attachmentFailure = AttachmentFailure(
                name: name,
                message: String(
                    localized:
                        "The location of this photo cannot be removed, so it was not added. See Settings › Attachments."
                ), isPhotoLocation: true)
            return nil
        }
    }

    /// The shared items (their records) whose photo was refused for its location and the user was told.
    private static var sharesRefusedForLocation = Set<String>()

    /// Whether the failure of the shared item `id` is to be shown: it waits in the mailbox and is tried again at every
    /// run, so only a photo refused for its location is said, and only once.
    func isNewRefusal(_ failure: AttachmentFailure?, ofShare id: String) -> Bool {
        failure?.isPhotoLocation == true && Self.sharesRefusedForLocation.insert(id).inserted
    }
}
