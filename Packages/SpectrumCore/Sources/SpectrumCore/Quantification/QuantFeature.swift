/// How one band is turned into a single number for quantification.
public enum BandMeasureKind: String, Sendable, Hashable, Codable, CaseIterable {
    /// Signed area between the curve and the band's baseline (``Spectrum/integrate(over:baseline:)``).
    case area
    /// Signed height above the band's baseline at the band's tallest point.
    case height
}

/// One band used for quantification: an x range, the line it is measured from, and
/// whether its area or its height counts.
///
/// The range is in the spectrum's own x unit. Spectra measured in different units
/// must be converted first; ``Spectrum/measure(_:)`` does not convert.
public struct QuantBand: Sendable, Hashable, Codable {
    /// A short label such as "C=O 1750". Only for display.
    public var name: String
    public var range: ClosedRange<Double>
    public var baseline: IntegrationBaseline
    public var kind: BandMeasureKind
    /// Which way the band points. nil follows the spectrum: dips for %T, peaks otherwise.
    /// Only used by ``BandMeasureKind/height``.
    public var direction: PeakDirection?

    public init(
        name: String = "",
        range: ClosedRange<Double>,
        baseline: IntegrationBaseline = .linear,
        kind: BandMeasureKind = .area,
        direction: PeakDirection? = nil
    ) {
        self.name = name
        self.range = range
        self.baseline = baseline
        self.kind = kind
        self.direction = direction
    }
}

/// The number a calibration is built on: one band, or the ratio of two bands.
///
/// A ratio cancels anything that scales the whole spectrum, such as film thickness,
/// path length or how hard an ATR sample was pressed, so it is the usual choice when
/// the amount of sample under the beam is not controlled.
public enum QuantFeature: Sendable, Hashable, Codable {
    case band(QuantBand)
    case ratio(numerator: QuantBand, denominator: QuantBand)

    /// The bands the feature reads, numerator first.
    public var bands: [QuantBand] {
        switch self {
        case .band(let band): [band]
        case .ratio(let numerator, let denominator): [numerator, denominator]
        }
    }
}

/// One feature measured on one spectrum, with the band values behind it.
public struct QuantMeasurement: Sendable, Hashable, Codable {
    /// The feature's value: the band value, or numerator ÷ denominator.
    public var value: Double
    /// The value of each band in ``QuantFeature/bands`` order.
    public var bandValues: [Double]
    /// For each band, the x of its tallest point when measuring height, else its centroid.
    public var bandPositions: [Double?]
    /// Things to check before trusting the value.
    public var warnings: [QuantWarning]
}

/// Reasons a measured value or a prediction may not be trustworthy. They are
/// indicators to look at, not proof that something is wrong.
public enum QuantWarning: String, Sendable, Hashable, Codable, CaseIterable {
    /// The spectrum is in %T. Transmittance is not proportional to concentration
    /// (Beer–Lambert law holds for absorbance), so a linear calibration on %T bands
    /// bends. Convert to absorbance first.
    case transmittance
    /// Part of a band's range lies outside the spectrum, so only the covered part was measured.
    case rangeClipped
    /// A ratio's denominator is close to zero relative to the numerator, so the ratio
    /// swings wildly with noise.
    case smallDenominator
    /// The prediction falls outside the concentrations the model was built from.
    case outsideCalibrationRange
    /// For a multivariate model: the spectrum's shape is unlike the calibration
    /// spectra (its residual or leverage is larger than any calibration spectrum's).
    case unverifiedPreprocessing
    case unverifiedSampleGrouping
    case unlikeCalibrationSpectra
}

extension Spectrum {
    /// Measures one band's area or height.
    public func measure(_ band: QuantBand) throws(QuantificationError) -> (value: Double, position: Double?, clipped: Bool) {
        let integration: IntegrationResult
        do {
            integration = try integrate(over: band.range, baseline: band.baseline)
        } catch {
            throw .bandOutsideData(name: band.name, range: band.range, available: xRange)
        }
        let clipped = integration.range != band.range
        switch band.kind {
        case .area:
            return (integration.area, integration.centroid, clipped)
        case .height:
            let sign = (band.direction ?? .natural(for: yUnit)).sign
            let range = integration.range
            let slope = (integration.baselineEnd - integration.baselineStart) / (range.upperBound - range.lowerBound)
            func net(_ x: Double, _ y: Double) -> Double {
                y - (integration.baselineStart + slope * (x - range.lowerBound))
            }
            // The interpolated ends count too, so a band edge that is the extreme
            // (a shoulder rising out of the range) is not replaced by the nearest sample.
            let readout = SpectrumReadout(self)
            var best: (net: Double, x: Double)?
            for x in [range.lowerBound, range.upperBound] {
                guard let y = readout.value(at: x) else { continue }
                let value = net(x, y)
                if best == nil || sign * value > sign * best!.net { best = (value, x) }
            }
            for (x, y) in zip(xValues, yValues) where range.contains(x) {
                let value = net(x, y)
                if best == nil || sign * value > sign * best!.net { best = (value, x) }
            }
            guard let best else { return (0, nil, clipped) }
            return (best.net, best.x, clipped)
        }
    }

    /// Measures a feature: one band, or the ratio of two.
    public func measure(_ feature: QuantFeature) throws(QuantificationError) -> QuantMeasurement {
        var warnings: [QuantWarning] = yUnit == .transmittancePercent ? [.transmittance] : []
        var values: [Double] = []
        var positions: [Double?] = []
        for band in feature.bands {
            let measured = try measure(band)
            values.append(measured.value)
            positions.append(measured.position)
            if measured.clipped && !warnings.contains(.rangeClipped) { warnings.append(.rangeClipped) }
        }
        let value: Double
        switch feature {
        case .band:
            value = values[0]
        case .ratio(_, let denominator):
            guard values[1] != 0 else { throw .zeroDenominator(name: denominator.name) }
            value = values[0] / values[1]
            if abs(values[1]) < 1e-3 * abs(values[0]) { warnings.append(.smallDenominator) }
        }
        // Huge values, or a tiny but nonzero denominator, can overflow to infinity.
        guard value.isFinite else { throw .nonFiniteValue("The measured value") }
        return QuantMeasurement(value: value, bandValues: values, bandPositions: positions, warnings: warnings)
    }
}
