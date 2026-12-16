import Foundation

extension RecipeQualification {
    /// Band measurements, removed signal and reference-region residuals, each
    /// reusing the existing integration and peak-picking code.
    enum Measuring {
        /// Median spacing of the distinct x values; nil with fewer than two.
        static func samplingInterval(_ samples: SortedSamples) -> Double? {
            var steps: [Double] = []
            steps.reserveCapacity(samples.count)
            for index in 1..<max(1, samples.count) where samples.x[index] > samples.x[index - 1] {
                steps.append(samples.x[index] - samples.x[index - 1])
            }
            guard !steps.isEmpty else { return nil }
            steps.sort()
            let middle = steps.count / 2
            return steps.count.isMultiple(of: 2) ? (steps[middle - 1] + steps[middle]) / 2 : steps[middle]
        }

        /// Points of `samples` with x inside `range`.
        static func points(in range: ClosedRange<Double>, _ samples: SortedSamples) -> Int {
            var count = 0
            for x in samples.x where range.contains(x) { count += 1 }
            return count
        }

        /// Why `band` cannot be measured on this raw spectrum at all, or nil.
        static func rawProblem(_ band: QualificationBand, raw: Spectrum, samples: SortedSamples, interval: Double?,
                               objective: QualificationObjective) -> String? {
            if let unit = objective.xUnit, unit != raw.xUnit {
                return "the bands are in \(unit.symbol) but the spectrum is in \(raw.xUnit.symbol)"
            }
            guard interval != nil else { return "the spectrum's grid spacing could not be found (fewer than two distinct x values)" }
            let data = raw.xRange
            guard band.range.lowerBound >= data.lowerBound, band.range.upperBound <= data.upperBound else {
                return "band \(span(band.range)) is not inside the data (\(span(data)))"
            }
            let inside = points(in: band.range, samples)
            if inside < objective.minimumPointsPerBand {
                return "band \(span(band.range)) holds \(inside) points; at least \(objective.minimumPointsPerBand) are needed at this grid spacing"
            }
            if let region = objective.excludedRegions.first(where: { $0.range.overlaps(band.range) }) {
                return "band overlaps the excluded region \(region.name)"
            }
            return nil
        }

        /// The band's measurement on one processed spectrum.
        static func measure(_ band: QualificationBand, on spectrum: Spectrum, raw: Spectrum, rawInterval: Double?,
                            objective: QualificationObjective) -> QualificationMeasurement {
            func missing(_ reason: String) -> QualificationMeasurement {
                QualificationMeasurement(band: band.name, value: nil, notAssessedReason: reason)
            }
            guard spectrum.xUnit == raw.xUnit else {
                return missing("the recipe changed x to \(spectrum.xUnit.symbol), so the band range no longer applies")
            }
            let data = spectrum.xRange
            guard band.range.lowerBound >= data.lowerBound, band.range.upperBound <= data.upperBound else {
                return missing("the recipe deleted part of the band: its output covers \(span(data)) only")
            }
            let samples = SortedSamples(spectrum)
            let inside = points(in: band.range, samples)
            if inside < objective.minimumPointsPerBand {
                return missing("the recipe left \(inside) points in the band; at least \(objective.minimumPointsPerBand) are needed")
            }
            if let gap = interiorGap(in: band.range, samples, rawInterval: rawInterval, raw: SortedSamples(raw)) {
                return missing("the recipe deleted interior points of the band (no data over \(span(gap))); integrating across the gap would hide it")
            }
            if spectrum.yValues.contains(where: { !$0.isFinite }) { return missing("the processed spectrum holds non-finite values") }

            switch band.measurement {
            case .area, .centroid:
                guard let integral = try? spectrum.integrate(over: band.range, baseline: band.baseline) else {
                    return missing("the band could not be integrated")
                }
                if band.measurement == .area { return QualificationMeasurement(band: band.name, value: integral.area) }
                guard let centroid = integral.centroid else { return missing("the net area is too close to zero for a centroid") }
                return QualificationMeasurement(band: band.name, value: centroid)
            case .position, .height, .fwhm:
                let peaks = spectrum.findPeaks(PeakSearchOptions(xRange: band.range, halfHeightReference: .prominenceBase))
                guard let peak = peaks.max(by: { $0.prominence < $1.prominence }) else {
                    return missing("no peak top inside the band")
                }
                switch band.measurement {
                case .position:
                    return QualificationMeasurement(band: band.name, value: peak.position)
                case .height:
                    var base = spectrum.yUnit == .transmittancePercent ? 100.0 : 0.0
                    if band.baseline == .linear,
                       let start = samples.interpolate(at: band.range.lowerBound), let end = samples.interpolate(at: band.range.upperBound) {
                        let fraction = (peak.position - band.range.lowerBound) / (band.range.upperBound - band.range.lowerBound)
                        base = start + fraction * (end - start)
                    }
                    return QualificationMeasurement(band: band.name, value: peak.height - base)
                default:
                    guard let width = peak.width else { return missing("one side of the peak never reaches half height inside the band") }
                    return QualificationMeasurement(band: band.name, value: width.fwhm)
                }
            }
        }

        /// A stretch inside (or straddling the ends of) `range` with no processed point,
        /// wider than 1.5 times both the raw sampling interval and the processed
        /// spectrum's own spacing, where the raw spectrum did have a point: data a
        /// step cut out of the band's interior. A spectrum resampled evenly onto a
        /// coarser grid has no such gap, and neither does a wide interval the raw
        /// spectrum already had. Nil when there is none.
        static func interiorGap(in range: ClosedRange<Double>, _ samples: SortedSamples, rawInterval: Double?,
                                raw: SortedSamples? = nil) -> ClosedRange<Double>? {
            guard let ownInterval = samplingInterval(samples) else { return nil }
            let limit = 1.5 * max(ownInterval, rawInterval ?? 0)
            // The points in the band plus the nearest one beyond each end.
            let first = max(0, samples.lowerBound(range.lowerBound) - 1)
            let last = min(samples.lowerBound(range.upperBound), samples.count - 1)
            guard last > first else { return nil }
            for index in (first + 1)...last {
                let low = samples.x[index - 1], high = samples.x[index]
                guard high - low > limit, high > range.lowerBound, low < range.upperBound else { continue }
                if let raw {
                    // Only a raw point strictly inside the gap shows the recipe removed data.
                    let slack = 1e-9 * max(1, abs(high - low))
                    let next = raw.lowerBound(low + slack)
                    guard next < raw.count, raw.x[next] < high - slack else { continue }
                }
                return low...high
            }
            return nil
        }

        /// Raw minus processed, on the raw grid. Fails when units changed, since the
        /// difference would then mix two kinds of number.
        static func removedSignal(raw: Spectrum, rawSamples: SortedSamples, processed: Spectrum,
                                  objective: QualificationObjective) -> Result<QualificationRemovedSignal, QualificationReason> {
            guard processed.xUnit == raw.xUnit, processed.yUnit == raw.yUnit else {
                return .failure(QualificationReason(message: "the recipe changed the units (\(processed.xUnit.symbol), \(processed.yUnit.rawValue)), so raw minus processed has no meaning"))
            }
            let sameGrid = processed.xValues == raw.xValues
            let output = SortedSamples(processed)
            var compared = 0, excluded = 0, deleted = 0, inBands = 0
            var sumSquares = 0.0, bandSquares = 0.0, largest = 0.0
            for index in raw.xValues.indices {
                let x = raw.xValues[index]
                if objective.excludedRegions.contains(where: { $0.range.contains(x) }) {
                    excluded += 1
                    continue
                }
                let value: Double? = sameGrid ? processed.yValues[index] : output.interpolate(at: x)
                guard let value else {
                    deleted += 1
                    continue
                }
                guard value.isFinite else {
                    return .failure(QualificationReason(message: "the processed spectrum holds non-finite values"))
                }
                let difference = raw.yValues[index] - value
                compared += 1
                sumSquares += difference * difference
                largest = max(largest, abs(difference))
                if objective.bands.contains(where: { $0.range.contains(x) }) {
                    inBands += 1
                    bandSquares += difference * difference
                }
            }
            guard compared > 0 else {
                return .failure(QualificationReason(message: "no raw point is both outside the excluded regions and inside the processed range"))
            }
            return .success(QualificationRemovedSignal(
                comparedPoints: compared, excludedPoints: excluded, deletedPoints: deleted, interpolated: !sameGrid,
                rms: (sumSquares / Double(compared)).squareRoot(), maxAbsolute: largest,
                bandShare: sumSquares > 0 ? bandSquares / sumSquares : nil,
                bandPointFraction: Double(inBands) / Double(compared)
            ))
        }

        /// The processed spectrum's level and structure in a band-free region.
        static func residual(_ region: QualificationRegion, in spectrum: Spectrum, raw: Spectrum) -> QualificationRegionResidual {
            func missing(_ reason: String, points: Int = 0) -> QualificationRegionResidual {
                QualificationRegionResidual(region: region.name, points: points, mean: nil, rmsAboutMean: nil, notAssessedReason: reason)
            }
            guard spectrum.xUnit == raw.xUnit else { return missing("the recipe changed the x unit") }
            let data = spectrum.xRange
            guard region.range.lowerBound >= data.lowerBound, region.range.upperBound <= data.upperBound else {
                return missing("the region \(span(region.range)) is not inside the data (\(span(data)))")
            }
            let rawSamples = SortedSamples(raw)
            if let gap = interiorGap(in: region.range, SortedSamples(spectrum), rawInterval: samplingInterval(rawSamples), raw: rawSamples) {
                return missing("the recipe deleted points inside the region (no data over \(span(gap)))")
            }
            let values = zip(spectrum.xValues, spectrum.yValues).filter { region.range.contains($0.0) }.map(\.1)
            guard values.count >= 2 else { return missing("fewer than two points in the region", points: values.count) }
            guard values.allSatisfy(\.isFinite) else { return missing("non-finite values in the region", points: values.count) }
            let mean = values.reduce(0, +) / Double(values.count)
            let rms = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
            return QualificationRegionResidual(region: region.name, points: values.count, mean: mean, rmsAboutMean: rms, notAssessedReason: nil)
        }

        static func span(_ range: ClosedRange<Double>) -> String {
            "\(Self.number(range.lowerBound))–\(Self.number(range.upperBound))"
        }

        static func number(_ value: Double) -> String {
            value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(format: "%g", value)
        }
    }
}
