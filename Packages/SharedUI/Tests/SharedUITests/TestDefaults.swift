import Foundation

/// The only way for a test to get a throwaway `UserDefaults` (#891; `scripts/check-test-defaults.sh` fails the build
/// on any other `UserDefaults(suiteName:)` in tests).
///
/// A real suite cannot be cleaned up: `removePersistentDomain(forName:)` leaves `~/Library/Preferences/<suite>.plist`
/// on the disk, and the preferences daemon writes that file seconds after the test (also after the test process
/// ended and after the file was deleted), so thousands of files piled up on a development Mac. The defaults of a
/// test therefore live in memory only: `MemoryDefaults` keeps the values itself and never reaches the daemon.
final class TestDefaults: @unchecked Sendable {
    let defaults: UserDefaults

    /// A fresh, empty set of defaults. `prefix` only names the test in a debugger; it has no effect.
    init(_ prefix: String = "note62-tests") {
        defaults = MemoryDefaults(name: prefix)
    }

    /// Forgets the values. Not needed for tidiness: the values are in memory and go away with the object, there is
    /// no file to delete. Tests that reuse one object for several checks may call it to start over.
    func cleanup() {
        (defaults as? MemoryDefaults)?.clear()
    }
}

/// `UserDefaults` that keeps its values in a dictionary. Overrides everything the app and the tests use to read and
/// write; nothing reaches the standard domain of the test process.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    let name: String

    init(name: String) {
        self.name = name
        // The standard domain is only the base class' own storage; every access below is overridden.
        super.init(suiteName: nil)!
    }

    func clear() {
        lock.lock()
        values.removeAll()
        lock.unlock()
    }

    private func read(_ key: String) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    private func write(_ value: Any?, _ key: String) {
        lock.withLock { values[key] = value }
        // Like a real `UserDefaults`: posted on the thread that wrote.
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
    }

    override func object(forKey defaultName: String) -> Any? { read(defaultName) }

    override func set(_ value: Any?, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ value: Int, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ value: Float, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ value: Double, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ value: Bool, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ url: URL?, forKey defaultName: String) { write(url, defaultName) }

    override func removeObject(forKey defaultName: String) { write(nil, defaultName) }

    override func string(forKey defaultName: String) -> String? { read(defaultName) as? String }
    override func array(forKey defaultName: String) -> [Any]? { read(defaultName) as? [Any] }
    override func dictionary(forKey defaultName: String) -> [String: Any]? { read(defaultName) as? [String: Any] }
    override func data(forKey defaultName: String) -> Data? { read(defaultName) as? Data }
    override func stringArray(forKey defaultName: String) -> [String]? { read(defaultName) as? [String] }
    override func url(forKey defaultName: String) -> URL? { read(defaultName) as? URL }

    override func integer(forKey defaultName: String) -> Int {
        (read(defaultName) as? NSNumber)?.intValue ?? Int(read(defaultName) as? String ?? "") ?? 0
    }

    override func float(forKey defaultName: String) -> Float {
        (read(defaultName) as? NSNumber)?.floatValue ?? Float(read(defaultName) as? String ?? "") ?? 0
    }

    override func double(forKey defaultName: String) -> Double {
        (read(defaultName) as? NSNumber)?.doubleValue ?? Double(read(defaultName) as? String ?? "") ?? 0
    }

    override func bool(forKey defaultName: String) -> Bool {
        if let number = read(defaultName) as? NSNumber { return number.boolValue }
        if let text = read(defaultName) as? String { return ["yes", "true", "1"].contains(text.lowercased()) }
        return false
    }

    override func dictionaryRepresentation() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    @discardableResult override func synchronize() -> Bool { true }
}
