import Foundation

public struct OrderedSelection: Equatable, Sendable {
    public let limit: Int
    public private(set) var ids: [String]

    public init(limit: Int = 10, ids: [String] = []) {
        self.limit = max(0, limit)
        self.ids = Array(ids.prefix(max(0, limit)))
    }

    public func contains(_ id: String) -> Bool {
        ids.contains(id)
    }

    public func number(of id: String) -> Int? {
        guard let index = ids.firstIndex(of: id) else {
            return nil
        }
        return index + 1
    }

    /// Returns whether the id is selected after toggling.
    @discardableResult
    public mutating func toggle(id: String) -> Bool {
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
            return false
        }
        guard ids.count < limit else {
            return false
        }
        ids.append(id)
        return true
    }
}
