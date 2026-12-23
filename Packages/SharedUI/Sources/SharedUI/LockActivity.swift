import Foundation

/// What the person does anywhere in the app, for the idle lock of every vault that is shown (docs/16): a touch or a
/// key in one window keeps the notes of the others unlocked too, as on the Mac.
@MainActor
public final class LockActivity {
    public static let shared = LockActivity()

    private let models = NSHashTable<VaultLockModel>.weakObjects()

    public init() {}

    public func follow(_ model: VaultLockModel) { models.add(model) }

    public func unfollow(_ model: VaultLockModel) { models.remove(model) }

    /// The person did something: postpones the automatic locking.
    public func noted() {
        for model in models.allObjects { model.noteActivity() }
    }
}
