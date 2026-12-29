#if os(macOS)
import Foundation
import Observation

/// Where the preferences of the support reminder are kept. The app keeps them in `UserDefaults`. A second,
/// synchronized store can stand beside it: `NSUbiquitousKeyValueStore` has the same two methods, but it needs the
/// iCloud entitlement the app does not have (docs/23).
public protocol SupportPreferenceStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: SupportPreferenceStore {}

/// The keys of the preferences. They hold no identity and nothing about a payment.
enum SupportKey {
    /// The first start on this Mac; never synchronized.
    static let firstLaunchAt = "firstLaunchAt"
    static let remindersDisabled = "remindersDisabled"
    static let nextReminderDate = "nextReminderDate"
}

/// The preferences as they were read.
struct SupportRecord: Equatable {
    static let firstDelay: TimeInterval = 30 * 86_400
    static let nextDelay: TimeInterval = 90 * 86_400

    var firstLaunchAt: Date?
    var remindersDisabled = false
    var nextReminderDate: Date?

    /// `nil` when a value is there but cannot be read: the reminder then stays hidden.
    init?(_ store: SupportPreferenceStore) {
        func read<T>(_ key: String, _ type: T.Type) throws -> T? {
            guard let value = store.object(forKey: key) else { return nil }
            guard let value = value as? T else { throw CocoaError(.coderReadCorrupt) }
            return value
        }
        do {
            firstLaunchAt = try read(SupportKey.firstLaunchAt, Date.self)
            remindersDisabled = try read(SupportKey.remindersDisabled, Bool.self) ?? false
            nextReminderDate = try read(SupportKey.nextReminderDate, Date.self)
        } catch {
            return nil
        }
    }

    /// Two devices: turned off wins, and so does the later date.
    func merged(with other: SupportRecord) -> SupportRecord {
        var result = self
        result.remindersDisabled = remindersDisabled || other.remindersDisabled
        result.nextReminderDate = [nextReminderDate, other.nextReminderDate].compactMap(\.self).max()
        return result
    }

    /// The first moment a reminder may be shown; `nil` when it never may.
    var nextPossible: Date? {
        guard !remindersDisabled, let firstLaunchAt else { return nil }
        return max(firstLaunchAt + Self.firstDelay, nextReminderDate ?? .distantPast)
    }
}

/// The voluntary support of the development in the Mac app (docs/23, #1051): when the badge in the tab bar is shown
/// and what the choices do. The app never learns about a payment; it only opens a page in the browser.
@MainActor @Observable
public final class SupportModel {
    /// The page about the contributions, the one place with its address. The site chooses the language itself.
    public static let pageURL = URL(string: "https://note62.com/support/")!

    /// Whether the badge is shown. Hidden until the preferences were read.
    public private(set) var isPrompting = false
    /// Whether the About window thanks: the page was opened since the app was started. Not stored.
    public private(set) var isThanking = false
    /// What is stored; `nil` when it cannot be read.
    private var record: SupportRecord?

    @ObservationIgnored private let local: SupportPreferenceStore
    @ObservationIgnored private let synced: SupportPreferenceStore?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let open: (URL) -> Bool
    @ObservationIgnored private let offerLink: (URL) -> Void

    /// - Parameters:
    ///   - synced: a store shared with other devices; `nil` keeps the choice on this Mac.
    ///   - open: opens the page in the browser and says whether it did.
    ///   - offerLink: offers to copy the link when the page did not open.
    public init(
        local: SupportPreferenceStore, synced: SupportPreferenceStore? = nil, now: @escaping () -> Date = Date.init,
        open: @escaping (URL) -> Bool, offerLink: @escaping (URL) -> Void
    ) {
        self.local = local
        self.synced = synced
        self.now = now
        self.open = open
        self.offerLink = offerLink
        reload()
    }

    /// Whether a reminder may ever be shown.
    public var remindersEnabled: Bool { record.map { !$0.remindersDisabled } ?? false }

    /// The first day a reminder may be shown; `nil` when the reminders are off.
    public var nextPossibleReminder: Date? { record?.nextPossible }

    /// The start of the app: the first one is remembered.
    public func noteLaunch() {
        reload()
        guard let record, record.firstLaunchAt == nil else { return }
        local.set(now(), forKey: SupportKey.firstLaunchAt)
        reload()
    }

    /// Shows the badge when its time has come. Called when the tab bar appears and when the app becomes active, so
    /// that nothing moves in the window while the user writes.
    public func promptIfDue() {
        reload()
        guard let next = record?.nextPossible else {
            isPrompting = false
            return
        }
        guard !isPrompting, now() >= next else { return }
        isPrompting = true
        postpone()
    }

    /// "Support Development", wherever it is: the reminders are turned off first, then the page opens. They stay off
    /// whether the user contributes or not.
    public func support() {
        setReminders(false)
        if open(Self.pageURL) {
            isThanking = true
        } else {
            offerLink(Self.pageURL)
        }
    }

    /// "Later" and closing the popover. Nothing when the popover closed after another choice.
    public func later() {
        guard isPrompting else { return }
        isPrompting = false
        reload()  // another device may have stored a later date
        postpone()
    }

    /// "Don't Show Again" (`false`) and the switch in Settings, the only way to turn the reminders on again.
    public func setReminders(_ enabled: Bool) {
        if enabled, record == nil {
            // Something stored cannot be read: the explicit choice starts over.
            for store in stores {
                store.set(nil, forKey: SupportKey.nextReminderDate)
                store.set(nil, forKey: SupportKey.firstLaunchAt)
            }
            local.set(now(), forKey: SupportKey.firstLaunchAt)
        }
        for store in stores { store.set(!enabled, forKey: SupportKey.remindersDisabled) }
        if !enabled { isPrompting = false }
        reload()
    }

    private var stores: [SupportPreferenceStore] { [local] + (synced.map { [$0] } ?? []) }

    /// The next reminder comes 90 days from now at the earliest; a later date that is already stored stays.
    private func postpone() {
        let date = max(now() + SupportRecord.nextDelay, record?.nextReminderDate ?? .distantPast)
        for store in stores { store.set(date, forKey: SupportKey.nextReminderDate) }
        reload()
    }

    private func reload() {
        guard let own = SupportRecord(local) else {
            record = nil
            return
        }
        guard let synced else {
            record = own
            return
        }
        record = SupportRecord(synced).map { own.merged(with: $0) }
    }
}
#endif
