import Foundation
import Testing
@testable import AIHubBar

/// Settings for a test, kept in memory: nothing is written to `~/Library/Preferences`, whether the test passes, fails
/// or crashes. `UserDefaults(suiteName:)` leaves a file there for good — after `removePersistentDomain` too, which
/// only empties it to 42 bytes; 104,000 of them had gathered by 2027-01-02. `scripts/test-leftovers.py` keeps the
/// tests to this class.
///
/// To «start the app again», make another `AppSettings` from the same object.
final class TestDefaults: UserDefaults {
    private let name: String
    private let lock = NSLock()
    private var persistent: [String: [String: Any]] = [:]
    private var volatile: [String: [String: Any]] = [:]

    /// `name` matters only to code that reads its own domain by name (`LegacyNames`).
    init(name: String = "test") {
        self.name = name
        super.init(suiteName: nil)! // nil is the one name that is never refused; every read and write below is ours
    }

    // MARK: Values

    override func object(forKey key: String) -> Any? {
        lock.withLock {
            volatile[UserDefaults.argumentDomain]?[key] ?? persistent[name]?[key] ?? volatile[UserDefaults.registrationDomain]?[key]
        }
    }

    override func set(_ value: Any?, forKey key: String) {
        let stored = value.map(Self.plist)
        lock.withLock { persistent[name, default: [:]][key] = stored }
    }

    override func removeObject(forKey key: String) { set(nil as Any?, forKey: key) }

    override func set(_ value: Int, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Float, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Double, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ value: Bool, forKey key: String) { set(value as Any?, forKey: key) }
    override func set(_ url: URL?, forKey key: String) { set(url?.absoluteString as Any?, forKey: key) }

    override func string(forKey key: String) -> String? {
        let value = object(forKey: key)
        return value as? String ?? (value as? NSNumber)?.stringValue
    }

    override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func url(forKey key: String) -> URL? { string(forKey: key).flatMap { URL(string: $0) } }

    // As the real ones: a number, or a text that reads as one, else zero.
    override func integer(forKey key: String) -> Int { number(key)?.intValue ?? text(key)?.integerValue ?? 0 }
    override func float(forKey key: String) -> Float { number(key)?.floatValue ?? text(key)?.floatValue ?? 0 }
    override func double(forKey key: String) -> Double { number(key)?.doubleValue ?? text(key)?.doubleValue ?? 0 }
    override func bool(forKey key: String) -> Bool { number(key)?.boolValue ?? text(key)?.boolValue ?? false }

    private func number(_ key: String) -> NSNumber? { object(forKey: key) as? NSNumber }
    private func text(_ key: String) -> NSString? { (object(forKey: key) as? String) as NSString? }

    // MARK: Domains

    override func register(defaults values: [String: Any]) {
        lock.withLock { volatile[UserDefaults.registrationDomain, default: [:]].merge(values) { _, new in new } }
    }

    override func persistentDomain(forName domain: String) -> [String: Any]? { lock.withLock { persistent[domain] } }

    override func setPersistentDomain(_ values: [String: Any], forName domain: String) {
        let stored = values.mapValues(Self.plist)
        lock.withLock { persistent[domain] = stored }
    }

    override func removePersistentDomain(forName domain: String) { lock.withLock { persistent[domain] = nil } }

    override var volatileDomainNames: [String] { lock.withLock { Array(volatile.keys) } }
    override func volatileDomain(forName domain: String) -> [String: Any] { lock.withLock { volatile[domain] ?? [:] } }
    override func setVolatileDomain(_ values: [String: Any], forName domain: String) { lock.withLock { volatile[domain] = values } }
    override func removeVolatileDomain(forName domain: String) { lock.withLock { volatile[domain] = nil } }

    override func dictionaryRepresentation() -> [String: Any] {
        lock.withLock {
            [persistent[name], volatile[UserDefaults.argumentDomain]].compactMap { $0 }
                .reduce(volatile[UserDefaults.registrationDomain] ?? [:]) { $0.merging($1) { _, new in new } }
        }
    }

    override func synchronize() -> Bool { true }

    /// What the preferences file would give back. A value it cannot hold stops the test, as the real one stops the app.
    private static func plist(_ value: Any) -> Any {
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: ["v": value], format: .binary, options: 0)
            let back = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            return back?["v"] ?? value
        } catch {
            preconditionFailure("UserDefaults cannot hold \(type(of: value)): \(error)")
        }
    }
}

struct TestDefaultsTests {
    @Test func holdsWhatTheRealOnesHold() throws {
        let defaults = TestDefaults()
        #expect(defaults.object(forKey: "a") == nil && defaults.integer(forKey: "a") == 0 && !defaults.bool(forKey: "a"))
        defaults.set(7, forKey: "int")
        defaults.set(1.5, forKey: "double")
        defaults.set(true, forKey: "bool")
        defaults.set("42", forKey: "text")
        defaults.set(["x", "y"], forKey: "list")
        defaults.set(["k": 1], forKey: "map")
        defaults.set(Data([1, 2]), forKey: "data")
        #expect(defaults.integer(forKey: "int") == 7 && defaults.string(forKey: "int") == "7")
        #expect(defaults.double(forKey: "double") == 1.5)
        #expect(defaults.bool(forKey: "bool") && defaults.object(forKey: "bool") as? Bool == true)
        #expect(defaults.integer(forKey: "text") == 42 && defaults.data(forKey: "text") == nil)
        #expect(defaults.stringArray(forKey: "list") == ["x", "y"])
        #expect(defaults.dictionary(forKey: "map") as? [String: Int] == ["k": 1])
        #expect(defaults.data(forKey: "data") == Data([1, 2]))
        defaults.removeObject(forKey: "int")
        defaults.set(nil, forKey: "text")
        #expect(defaults.object(forKey: "int") == nil && defaults.object(forKey: "text") == nil)
    }

    @Test func nothingReachesTheRealSettingsOrAnotherTest() {
        let key = "test-defaults-\(UUID().uuidString)"
        let defaults = TestDefaults()
        defaults.set(1, forKey: key)
        defaults.set("x", forKey: key)
        defaults.set(true, forKey: key)
        #expect(UserDefaults.standard.object(forKey: key) == nil)
        #expect(TestDefaults().object(forKey: key) == nil)
    }
}
