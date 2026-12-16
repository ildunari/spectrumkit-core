import Foundation

/// One number a recipe measures on every spectrum, which replicate statistics
/// summarize across a group.
public enum BatchMeasurement: Sendable, Hashable, Codable {
    /// Position of the most prominent peak.
    case strongestPeakPosition
    /// How many peaks were picked.
    case peakCount
    /// An integration's area, by ``RecipeIntegration/id``.
    case integrationArea(UUID)
    /// An integration's centroid, by ``RecipeIntegration/id``.
    case integrationCentroid(UUID)
    /// A fitted component's center, by ``RecipeFit/id`` and component index from 0.
    case fitComponentCenter(fit: UUID, index: Int)
    /// A fitted component's area, by ``RecipeFit/id`` and component index from 0.
    case fitComponentArea(fit: UUID, index: Int)
    /// A fit's R².
    case fitRSquared(UUID)
    /// A predicted concentration, by ``RecipeQuantification/id``.
    case concentration(UUID)

    /// Every measurement `recipe` takes, in the batch export's column order.
    public static func all(in recipe: Recipe) -> [BatchMeasurement] {
        var list: [BatchMeasurement] = []
        if recipe.analysis.peaks != nil { list += [.peakCount, .strongestPeakPosition] }
        for integration in recipe.analysis.integrations {
            list += [.integrationArea(integration.id), .integrationCentroid(integration.id)]
        }
        // Components are matched by position in the fit (sorted by center), as the
        // batch export's "peak 1, peak 2" columns are.
        for fit in recipe.analysis.fits {
            for index in 0..<fit.componentCapacity {
                list += [.fitComponentCenter(fit: fit.id, index: index), .fitComponentArea(fit: fit.id, index: index)]
            }
            list.append(.fitRSquared(fit.id))
        }
        list += recipe.analysis.quantifications.map { .concentration($0.id) }
        return list
    }

    /// The column name, as the batch export writes it.
    public func label(in recipe: Recipe) -> String {
        switch self {
        case .strongestPeakPosition: "Strongest peak"
        case .peakCount: "Peaks"
        case let .integrationArea(id): "\(integrationName(id, recipe)) area"
        case let .integrationCentroid(id): "\(integrationName(id, recipe)) centroid"
        case let .fitComponentCenter(fit, index): "\(fitName(fit, recipe)) peak \(index + 1) center"
        case let .fitComponentArea(fit, index): "\(fitName(fit, recipe)) peak \(index + 1) area"
        case let .fitRSquared(fit): "\(fitName(fit, recipe)) R²"
        case let .concentration(id): recipe.analysis.quantifications.first { $0.id == id }?.label ?? "Concentration"
        }
    }

    /// The value in `result`, or nil where it was not measured (a failed spectrum,
    /// a range outside the data, no peaks).
    public func value(in result: BatchItemResult) -> Double? {
        guard result.processed != nil else { return nil }
        switch self {
        case .strongestPeakPosition: return result.strongestPeak?.position
        case .peakCount: return Double(result.peaks.count)
        case let .integrationArea(id): return result.integrations[id]?.area
        case let .integrationCentroid(id): return result.integrations[id]?.centroid
        case let .fitComponentCenter(fit, index):
            return result.fits[fit].flatMap { index < $0.components.count ? $0.components[index].center : nil }
        case let .fitComponentArea(fit, index):
            return result.fits[fit].flatMap { index < $0.components.count ? $0.components[index].area : nil }
        case let .fitRSquared(fit): return result.fits[fit]?.rSquared
        case let .concentration(id): return result.quantifications[id]?.reportableConcentration
        }
    }

    /// Whether the value means the same whatever the spectra's x and y units: a
    /// count, or a concentration in the method's unit.
    public var isUnitFree: Bool {
        switch self {
        case .peakCount, .concentration: true
        default: false
        }
    }

    private func fitName(_ id: UUID, _ recipe: Recipe) -> String {
        recipe.analysis.fits.first { $0.id == id }?.name ?? "Fit"
    }

    private func integrationName(_ id: UUID, _ recipe: Recipe) -> String {
        recipe.analysis.integrations.first { $0.id == id }?.name ?? "Integration"
    }
}

/// One replicate group's batch results, summarized.
public struct ReplicateGroupSummary: Sendable, Hashable, Identifiable {
    public var id: UUID { group.id }
    public var group: ReplicateGroup
    /// Members that have a result and did not fail, in group order.
    public var includedIDs: [UUID]
    /// Members whose spectrum failed (a step threw), left out of every statistic.
    public var failedIDs: [UUID]
    /// Members with no result at all, such as spectra a stopped run never reached.
    public var missingIDs: [UUID]
    /// Statistics per measurement. A measurement missing in some members (a range
    /// outside one spectrum's data) is summarized over the members that have it;
    /// its ``SummaryStatistics/count`` says how many.
    public var statistics: [BatchMeasurement: SummaryStatistics]
}

public enum ReplicateResults {
    /// Summarizes `results` group by group: mean, SD, RSD and confidence interval of
    /// each measurement `recipe` takes. Flagged results count (their flags are
    /// still in the per-spectrum table); failed ones do not.
    public static func summarize(
        _ results: [BatchItemResult],
        groups: [ReplicateGroup],
        recipe: Recipe,
        confidenceLevel: Double = 0.95
    ) -> [ReplicateGroupSummary] {
        let byID = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let measurements = BatchMeasurement.all(in: recipe)
        return groups.map { group in
            var included: [BatchItemResult] = []
            var failed: [UUID] = []
            var missing: [UUID] = []
            for id in group.memberIDs {
                guard let result = byID[id] else { missing.append(id); continue }
                if result.status == .failed { failed.append(id) } else { included.append(result) }
            }
            // Automatic fits find a different number of peaks in some members, so
            // "peak 2" by position is not the same band in every member; match
            // components by center instead.
            var aligned: [UUID: [UUID: [Int: RecipeFitComponentSummary]]] = [:]
            for fit in recipe.analysis.fits {
                if case .automatic = fit.seeding {
                    aligned[fit.id] = alignedComponents(included, fit: fit.id, capacity: fit.componentCapacity)
                }
            }
            func value(_ measurement: BatchMeasurement, _ result: BatchItemResult) -> Double? {
                switch measurement {
                case let .fitComponentCenter(fit, index) where aligned[fit] != nil:
                    return aligned[fit]?[result.id]?[index]?.center
                case let .fitComponentArea(fit, index) where aligned[fit] != nil:
                    return aligned[fit]?[result.id]?[index]?.area
                default:
                    return measurement.value(in: result)
                }
            }
            // Areas and positions in different units (absorbance and %T, nm and
            // cm⁻¹) cannot be pooled; with mixed units only the peak count and
            // concentrations (in the method's own unit) are.
            let units = Set(included.compactMap { $0.processed.map { "\($0.xUnit.rawValue)|\($0.yUnit.rawValue)" } })
            var statistics: [BatchMeasurement: SummaryStatistics] = [:]
            for measurement in measurements where units.count <= 1 || measurement.isUnitFree {
                let values = included.compactMap { value(measurement, $0) }
                statistics[measurement] = SummaryStatistics(values, confidenceLevel: confidenceLevel)
            }
            return ReplicateGroupSummary(
                group: group, includedIDs: included.map(\.id), failedIDs: failed,
                missingIDs: missing, statistics: statistics
            )
        }
    }

    /// Each member's fitted components of one fit, by slot. Slots are bands: all
    /// members' components are pooled in center order, and a component joins the
    /// current slot when its center is within half the median FWHM of the slot's
    /// mean center and that member has no component there yet; otherwise it opens
    /// a new slot. Members that each found a different subset of the bands
    /// ([100, 300] and [200, 300]) give three slots, not two mixed ones, and a
    /// member that missed a band leaves that slot empty instead of moving its next
    /// band into it. When there are more slots than ``RecipeFit/componentCapacity``,
    /// the ones the most members found are kept. Slots are numbered by center.
    static func alignedComponents(_ results: [BatchItemResult], fit: UUID, capacity: Int) -> [UUID: [Int: RecipeFitComponentSummary]] {
        var pooled: [(member: UUID, component: RecipeFitComponentSummary)] = []
        for result in results {
            for component in result.fits[fit]?.components ?? [] { pooled.append((result.id, component)) }
        }
        guard !pooled.isEmpty, capacity > 0 else { return [:] }
        pooled.sort { $0.component.center < $1.component.center }
        let widths = pooled.map(\.component.fwhm).filter { $0.isFinite && $0 > 0 }.sorted()
        let median = widths.isEmpty ? 0
            : widths.count % 2 == 1 ? widths[widths.count / 2]
            : (widths[widths.count / 2 - 1] + widths[widths.count / 2]) / 2
        let tolerance = median / 2

        var slots: [(sum: Double, members: [UUID: RecipeFitComponentSummary])] = []
        for (member, component) in pooled {
            if let last = slots.last,
               last.members[member] == nil,
               abs(component.center - last.sum / Double(last.members.count)) <= tolerance {
                slots[slots.count - 1].sum += component.center
                slots[slots.count - 1].members[member] = component
            } else {
                slots.append((component.center, [member: component]))
            }
        }
        // Keep the bands most members found, then number them by center.
        let kept = slots.enumerated()
            .sorted { ($0.element.members.count, -$0.offset) > ($1.element.members.count, -$1.offset) }
            .prefix(capacity)
            .sorted { $0.offset < $1.offset }
            .map(\.element.members)
        var aligned: [UUID: [Int: RecipeFitComponentSummary]] = [:]
        for (index, members) in kept.enumerated() {
            for (member, component) in members { aligned[member, default: [:]][index] = component }
        }
        return aligned
    }
}
