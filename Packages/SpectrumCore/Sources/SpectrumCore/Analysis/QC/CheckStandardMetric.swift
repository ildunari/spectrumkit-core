import Foundation

/// What a check-standard metric measures.
public enum CheckStandardMetricKind: String, Sendable, Hashable, Codable, CaseIterable {
    /// Position of the band top in the window: the most prominent local maximum
    /// (minimum for %T and %R) found by ``Spectrum/peak(near:within:direction:baseReach:)``,
    /// refined by a parabola through the top three points. In x units. A top less
    /// than 10× the trace's rms noise above its base is not a band: not assessed.
    case position
    /// Area-weighted mean x over the window, above a straight line joining the curve
    /// at the window ends (``Spectrum/integrate(over:baseline:coverage:gapPolicy:)``,
    /// linear baseline). In x units.
    case centroid
    /// Signed area over the window above the same straight line, in y unit × x unit.
    case area
    /// Rms noise in a region the user declares flat: 1.4826 × MAD of second
    /// differences / √6, the estimator ``Spectrum/qualityReport(_:)`` uses, in the
    /// spectrum's own y unit. Bands inside the region inflate it.
    case noise
}

/// One declared metric: a kind and the x window it is measured over, in the
/// spectrum's x unit.
public struct CheckStandardMetric: Sendable, Hashable, Codable, Identifiable {
    public var kind: CheckStandardMetricKind
    public var range: ClosedRange<Double>

    public init(kind: CheckStandardMetricKind, range: ClosedRange<Double>) {
        self.kind = kind
        self.range = range
    }

    /// For example "position@1601:1603", stable across runs and files.
    public var id: String {
        "\(kind.rawValue)@\(Self.format(range.lowerBound)):\(Self.format(range.upperBound))"
    }

    static func format(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }
}

/// One metric measured on one spectrum: a value, or why there is none.
public struct CheckStandardMeasurement: Sendable, Hashable, Codable {
    public var metric: String
    public var value: Double?
    /// Why the value could not be computed (no band in the window, window outside the
    /// data, too few points for the noise). nil when ``value`` is set.
    public var notAssessedReason: String?

    public init(metric: String, value: Double?, notAssessedReason: String? = nil) {
        self.metric = metric
        self.value = value
        self.notAssessedReason = value == nil ? (notAssessedReason ?? "Not measured.") : nil
    }
}

/// One check-standard acquisition: its name, when it was acquired, its units and
/// the declared metrics measured on it. The spectrum itself is not kept or changed.
public struct CheckStandardRun: Sendable, Hashable, Codable {
    public var name: String
    public var acquired: QCAcquisitionTime?
    public var dateSource: QCDateSource
    public var xUnit: XUnit
    public var yUnit: YUnit
    /// In the order of the metrics measured.
    public var measurements: [CheckStandardMeasurement]

    public init(name: String, acquired: QCAcquisitionTime?, dateSource: QCDateSource,
                xUnit: XUnit, yUnit: YUnit, measurements: [CheckStandardMeasurement]) {
        self.name = name
        self.acquired = acquired
        self.dateSource = acquired == nil ? .unknown : dateSource
        self.xUnit = xUnit
        self.yUnit = yUnit
        self.measurements = measurements
    }

    /// Measures `metrics` on `spectrum`.
    public init(measuring spectrum: Spectrum, metrics: [CheckStandardMetric], name: String? = nil,
                acquired: QCAcquisitionTime?, dateSource: QCDateSource) {
        self.init(name: name ?? spectrum.name, acquired: acquired, dateSource: dateSource,
                  xUnit: spectrum.xUnit, yUnit: spectrum.yUnit,
                  measurements: spectrum.measureCheckStandard(metrics))
    }

    public func value(of metric: String) -> CheckStandardMeasurement? {
        measurements.first { $0.metric == metric }
    }
}

extension Spectrum {
    /// A band top must rise this many times the trace's rms noise above its
    /// prominence base to have a position.
    static let minimumBandProminence = 10.0

    /// Measures each metric. Nothing here changes the spectrum; a metric that cannot
    /// be measured gets a reason instead of a value.
    public func measureCheckStandard(_ metrics: [CheckStandardMetric]) -> [CheckStandardMeasurement] {
        let prepared = prepareIntegration()
        let sorted = SortedSamples(self)
        // Rms noise over the whole trace, in its own y unit: bands are smooth over
        // several points, so the median of second differences ignores them.
        let wholeNoise = QualitySignal.roughness(sorted.y, at: Array(sorted.y.indices))
        return metrics.map { metric in
            let range = metric.range
            guard range.lowerBound.isFinite, range.upperBound.isFinite, range.lowerBound < range.upperBound else {
                return CheckStandardMeasurement(metric: metric.id, value: nil, notAssessedReason: "The window is empty.")
            }
            guard range.lowerBound >= xRange.lowerBound, range.upperBound <= xRange.upperBound else {
                return CheckStandardMeasurement(metric: metric.id, value: nil, notAssessedReason:
                    "The window \(metric.id) is not fully inside the data (\(CheckStandardMetric.format(xRange.lowerBound))–\(CheckStandardMetric.format(xRange.upperBound))).")
            }
            switch metric.kind {
            case .position:
                let center = (range.lowerBound + range.upperBound) / 2
                guard let peak = peak(near: center, within: range, direction: .natural(for: yUnit)) else {
                    return CheckStandardMeasurement(metric: metric.id, value: nil, notAssessedReason: "No band top inside \(metric.id).")
                }
                // On a blank or a missing band the "top" is a noise wiggle, whose position means nothing.
                if let noise = wholeNoise, peak.prominence < Self.minimumBandProminence * noise {
                    return CheckStandardMeasurement(metric: metric.id, value: nil, notAssessedReason:
                        "The largest top inside \(metric.id) rises only \(Spectrum.number(peak.prominence)), under \(Spectrum.round(Self.minimumBandProminence))× the noise (\(Spectrum.number(noise))): no band to locate.")
                }
                return CheckStandardMeasurement(metric: metric.id, value: peak.position)
            case .centroid, .area:
                do {
                    let result = try prepared.integrate(over: range, baseline: .linear)
                    if metric.kind == .area { return CheckStandardMeasurement(metric: metric.id, value: result.area) }
                    return CheckStandardMeasurement(metric: metric.id, value: result.centroid, notAssessedReason:
                        "The net area in \(metric.id) is too close to zero for a centroid.")
                } catch {
                    return CheckStandardMeasurement(metric: metric.id, value: nil, notAssessedReason: "Could not integrate \(metric.id): \(error).")
                }
            case .noise:
                let inside = sorted.x.indices.filter { range.contains(sorted.x[$0]) }
                guard let noise = QualitySignal.roughness(sorted.y, at: inside) else {
                    return CheckStandardMeasurement(metric: metric.id, value: nil, notAssessedReason:
                        "Only \(inside.count) points in \(metric.id); the noise estimate needs at least ten in a row.")
                }
                return CheckStandardMeasurement(metric: metric.id, value: noise)
            }
        }
    }
}
