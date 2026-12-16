import Foundation

/// Which spectra Flip Through shows: a window of `size` consecutive items out of
/// `count`, starting at `start`. Stepping moves a whole window; the last window
/// ends on the last item, so every window is full while there are enough items.
public struct FlipThrough: Sendable, Hashable {
    /// The window sizes a person can pick.
    public static let sizeRange = 1...20
    public static let defaultSize = 5

    public private(set) var count: Int
    public private(set) var size: Int
    public private(set) var start: Int

    /// `size` is kept in ``sizeRange`` and `start` inside the items.
    public init(count: Int, size: Int = FlipThrough.defaultSize, start: Int = 0) {
        self.count = max(count, 0)
        self.size = min(max(size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
        self.start = 0
        self.start = clampedStart(start)
    }

    /// The positions shown, in item order.
    public var indices: Range<Int> {
        start..<min(start + size, count)
    }

    /// The largest start: the window that ends on the last item.
    public var lastStart: Int {
        max(count - size, 0)
    }

    public var canStepBackward: Bool { start > 0 }
    public var canStepForward: Bool { start < lastStart }

    /// Moves `windows` whole windows forward (positive) or back, stopping at the ends.
    public mutating func step(_ windows: Int) {
        start = clampedStart(start + windows * size)
    }

    /// Jumps so the window starts at `position` (the slider).
    public mutating func move(to position: Int) {
        start = clampedStart(position)
    }

    /// Changes the window size, keeping the first shown item in view.
    public mutating func resize(to newSize: Int) {
        size = min(max(newSize, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
        start = clampedStart(start)
    }

    /// Follows a change in the number of items, keeping the start where it can.
    public mutating func setCount(_ newCount: Int) {
        count = max(newCount, 0)
        start = clampedStart(start)
    }

    /// "6–10 of 42", one-based, for the bar and VoiceOver.
    public var summary: String {
        guard count > 0 else { return "None" }
        let range = indices
        let first = range.lowerBound + 1, last = range.upperBound
        return first == last ? "\(first) of \(count)" : "\(first)–\(last) of \(count)"
    }

    private func clampedStart(_ value: Int) -> Int {
        min(max(value, 0), lastStart)
    }

    /// The items of `items` in the window.
    public func shown<T>(_ items: [T]) -> ArraySlice<T> {
        let range = indices.clamped(to: items.indices)
        return items[range]
    }
}
