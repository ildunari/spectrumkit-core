/// A spectrum's points rearranged into ascending x order, with a map back to the
/// original positions.
///
/// FTIR files usually store points from high to low wavenumber, and a few store
/// them unsorted. Every analysis routine works on ascending x so the math only
/// has one case to handle, then reports indices in the spectrum's own order.
struct SortedSamples: Sendable {
    let x: [Double]
    let y: [Double]
    /// `originalIndex[i]` is the index in the spectrum's arrays of sorted point `i`.
    let originalIndex: [Int]

    init(_ spectrum: Spectrum) {
        self.init(x: spectrum.xValues, y: spectrum.yValues)
    }

    init(x: [Double], y: [Double]) {
        precondition(x.count == y.count && !x.isEmpty)
        let n = x.count
        if Self.isNondecreasing(x) {
            self.x = x
            self.y = y
            self.originalIndex = Array(0..<n)
        } else if Self.isStrictlyIncreasing(x.reversed()) {
            // Only a strictly decreasing axis can simply be reversed: reversing a
            // repeated x would put its later point first, against the rule below.
            self.x = x.reversed()
            self.y = y.reversed()
            self.originalIndex = Array((0..<n).reversed())
        } else {
            // A stable sort keeps duplicate x values in file order.
            let order = (0..<n).sorted { a, b in x[a] < x[b] || (x[a] == x[b] && a < b) }
            self.x = order.map { x[$0] }
            self.y = order.map { y[$0] }
            self.originalIndex = order
        }
    }

    var count: Int { x.count }
    var lowerX: Double { x[0] }
    var upperX: Double { x[x.count - 1] }

    /// Index of the first point whose x is not below `value` (`count` if none).
    func lowerBound(_ value: Double) -> Int {
        var low = 0
        var high = x.count
        while low < high {
            let mid = (low + high) / 2
            if x[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Straight-line interpolation of y at `value`, or `nil` outside the data.
    ///
    /// At a duplicated x the first stored point wins.
    func interpolate(at value: Double) -> Double? {
        guard value.isFinite, value >= lowerX, value <= upperX else { return nil }
        let upper = lowerBound(value)
        if x[upper] == value { return y[upper] }
        let lower = upper - 1
        let fraction = (value - x[lower]) / (x[upper] - x[lower])
        return y[lower] + fraction * (y[upper] - y[lower])
    }

    private static func isNondecreasing<C: Collection>(_ values: C) -> Bool where C.Element == Double {
        zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }
    }

    private static func isStrictlyIncreasing<C: Collection>(_ values: C) -> Bool where C.Element == Double {
        zip(values, values.dropFirst()).allSatisfy { $0 < $1 }
    }
}
