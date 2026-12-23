/// What keeps a running conversion alive on a device that suspends apps in the background (iOS, `docs/06-sync.md`):
/// time of the system after the app leaves the foreground, and a screen that does not fall asleep. A conversion is
/// never left to be frozen and go on later, when other devices may have written to the old place meanwhile: when the
/// time runs out it is cancelled, which keeps the account on the old place.
@MainActor
public final class ConversionKeepAlive {
    private let time: any BackgroundTime
    private let keepAwake: (Bool) -> Void
    private var task: Int?
    /// The system refused the time: the app can be suspended as soon as it leaves the foreground.
    private(set) var isRefused = false

    public init(time: any BackgroundTime, keepAwake: @escaping (Bool) -> Void) {
        self.time = time
        self.keepAwake = keepAwake
    }

    /// Before the conversion runs. `expired` is called when the time is about to run out.
    func begin(expired: @escaping @MainActor () -> Void) {
        end()
        keepAwake(true)
        task = time.begin { [weak self] in
            expired()
            // The system wants the task back at once; the cancelled conversion cleans up as long as the app runs.
            self?.endTask()
        }
        isRefused = task == nil
    }

    /// After the conversion, however it ended.
    func end() {
        keepAwake(false)
        endTask()
        isRefused = false
    }

    private func endTask() {
        if let task { time.end(task) }
        task = nil
    }
}
