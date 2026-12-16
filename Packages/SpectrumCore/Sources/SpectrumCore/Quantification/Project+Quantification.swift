import Foundation

extension Project {
    /// The newest version of each saved method, in the order they were first saved.
    public var currentQuantMethods: [QuantMethod] {
        var seen: [UUID] = []
        for method in quantMethods where !seen.contains(method.id) { seen.append(method.id) }
        return seen.compactMap { latestQuantMethod(id: $0) }
    }

    /// The newest version of a method.
    public func latestQuantMethod(id: UUID) -> QuantMethod? {
        quantMethods.filter { $0.id == id }.max { $0.version < $1.version }
    }

    /// One exact version of a method, for explaining a result made with it.
    public func quantMethod(id: UUID, version: Int) -> QuantMethod? {
        quantMethods.first { $0.id == id && $0.version == version }
    }

    /// Saves a method. A method whose id is already saved is stored as the next
    /// version after the newest one; earlier versions are kept unchanged.
    /// Returns what was stored.
    @discardableResult
    public mutating func saveQuantMethod(_ method: QuantMethod) -> QuantMethod {
        var stored = method
        if let latest = latestQuantMethod(id: method.id) {
            stored.version = latest.version + 1
        }
        quantMethods.append(stored)
        return stored
    }

    /// Removes every version of a method.
    public mutating func removeQuantMethod(id: UUID) {
        quantMethods.removeAll { $0.id == id }
    }
}
