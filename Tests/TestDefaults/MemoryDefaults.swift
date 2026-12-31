import Foundation

/// Settings in memory, for tests. A suite in the temp folder can give the process that wrote it the old value for good:
/// measured on the GitHub runner, about 5 minutes after its start. The typed getters and setters go through these three.
public final class MemoryDefaults: UserDefaults {
    /// Property lists, so a value keeps its type, is a copy, and stops the test when the real one cannot store it.
    private var values: [String: Data] = [:]

    override public func object(forKey key: String) -> Any? {
        values[key].map { try! PropertyListSerialization.propertyList(from: $0, format: nil) }
    }

    override public func set(_ value: Any?, forKey key: String) {
        values[key] = value.map { try! PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) }
    }

    override public func removeObject(forKey key: String) { values[key] = nil }
}
