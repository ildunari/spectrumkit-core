import Foundation

/// Reads a sample sheet: a CSV or TSV table with one row per spectrum.
///
/// Header names are matched without case, spaces, `_` or `-`:
///
/// | Column | Header names | Required |
/// | --- | --- | --- |
/// | spectrum | file, spectrum, name, filename | yes |
/// | specimen | specimen, specimen id, sample, sample id | yes |
/// | batch | batch, preparation batch, prep batch | yes |
/// | technical replicate | replicate, technical replicate, scan, rep | no (row order within the specimen) |
/// | condition | condition, group, treatment | yes |
/// | independent unit | unit, independent unit, unit level | no, when the caller declares it |
/// | pair | pair, pair id | no |
/// | excluded | excluded, exclude | no |
/// | reason | reason, exclusion reason | needed for each excluded row |
///
/// Other columns are ignored. The delimiter is a tab when the header has one,
/// else a semicolon when the header has one and no comma, else a comma.
public enum SampleSheetParser {
    enum Column: String, CaseIterable {
        case spectrum, specimen, batch, replicate, condition, unit, pair, excluded, reason

        var label: String {
            switch self {
            case .replicate: "technical replicate"
            case .unit: "independent unit"
            case .pair: "pair ID"
            case .reason: "exclusion reason"
            default: rawValue
            }
        }

        var aliases: [String] {
            switch self {
            case .spectrum: ["file", "spectrum", "name", "filename", "spectrumname"]
            case .specimen: ["specimen", "specimenid", "sample", "sampleid"]
            case .batch: ["batch", "preparationbatch", "prepbatch", "batchid"]
            case .replicate: ["replicate", "technicalreplicate", "scan", "rep"]
            case .condition: ["condition", "group", "treatment"]
            case .unit: ["unit", "independentunit", "unitlevel", "independentunitlevel"]
            case .pair: ["pair", "pairid"]
            case .excluded: ["excluded", "exclude"]
            case .reason: ["reason", "exclusionreason"]
            }
        }
    }

    /// Parses sheet file bytes. `unitLevel` declares the independent unit when the
    /// sheet has no unit column; a sheet's own column must agree with it.
    public static func parse(_ data: Data, unitLevel: IndependentUnitLevel? = nil) throws(SampleSheetError) -> SampleSheet {
        let text: String
        do { text = try CSVTextReader.decode(data) } catch { throw .unreadableText }
        return try parse(text, unitLevel: unitLevel)
    }

    public static func parse(_ text: String, unitLevel declared: IndependentUnitLevel? = nil) throws(SampleSheetError) -> SampleSheet {
        // The header is the first nonblank line, as `CSVTextReader.records` sees it.
        let firstLine = text.split(whereSeparator: \.isNewline)
            .first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""
        let guess: CSVDelimiter = firstLine.contains("\t") ? .tab
            : firstLine.contains(";") && !firstLine.contains(",") ? .semicolon : .comma
        // A quoted header cell can hold another delimiter, so the guess is only the
        // first try: the delimiter is the one whose parsed header has the required
        // columns. When none does, the guess's error is reported.
        var parsed: (records: [[String]], header: Int, columns: [Column: Int])?
        var guessError: SampleSheetError?
        for delimiter in [guess] + [CSVDelimiter.tab, .semicolon, .comma].filter({ $0 != guess }) {
            do throws(SampleSheetError) {
                let records: [[String]]
                do { records = try CSVTextReader.records(text, delimiter: delimiter) } catch {
                    if case let .malformedQuotes(detail) = error { throw SampleSheetError.malformedQuotes(detail: detail) }
                    throw SampleSheetError.unreadableText
                }
                guard let header = records.firstIndex(where: { !$0.isEmpty }) else { throw SampleSheetError.empty }
                parsed = (records, header, try columnIndices(records[header]))
                break
            } catch {
                if delimiter == guess { guessError = error }
            }
        }
        guard let (records, headerIndex, columns) = parsed else { throw guessError ?? .empty }

        var rows: [SampleSheetRow] = []
        var levels: [(line: Int, level: IndependentUnitLevel)] = []
        var replicateCounts: [String: Int] = [:]
        for (index, record) in records.enumerated() where index > headerIndex && !record.isEmpty {
            let line = index + 1
            func cell(_ column: Column) -> String? {
                guard let at = columns[column], at < record.count else { return nil }
                let value = record[at]
                return value.isEmpty ? nil : value
            }
            func required(_ column: Column) throws(SampleSheetError) -> String {
                guard let value = cell(column) else { throw .missingValue(line: line, column: column.label) }
                return value
            }
            let spectrum = try required(.spectrum)
            let specimen = try required(.specimen)
            let batch = try required(.batch)
            let condition = try required(.condition)
            replicateCounts[specimen, default: 0] += 1
            let replicate = cell(.replicate) ?? String(replicateCounts[specimen]!)
            if let value = cell(.unit) {
                guard let level = IndependentUnitLevel(rawValue: value.lowercased()) else {
                    throw .invalidUnitLevel(line: line, value: value)
                }
                levels.append((line, level))
            }
            let excluded = try cell(.excluded).map { value throws(SampleSheetError) -> Bool in
                switch value.lowercased() {
                case "yes", "y", "true", "1", "x", "excluded": return true
                case "no", "n", "false", "0": return false
                default: throw .invalidExcluded(line: line, value: value)
                }
            } ?? false
            let reason = cell(.reason)
            if excluded, reason == nil { throw .exclusionWithoutReason(line: line) }
            rows.append(SampleSheetRow(
                line: line, spectrum: spectrum, specimen: specimen, batch: batch, technicalReplicate: replicate,
                condition: condition, pairID: cell(.pair), isExcluded: excluded, exclusionReason: excluded ? reason : nil
            ))
        }
        guard !rows.isEmpty else { throw .empty }

        // The first row that disagrees with the declared level, or with the sheet's first.
        if let expected = declared ?? levels.first?.level, let other = levels.first(where: { $0.level != expected }) {
            let agreeing = levels.first { $0.level == expected }?.line
            throw .mixedUnitLevels(lines: (agreeing.map { [$0] } ?? []) + [other.line])
        }
        guard let level = declared ?? levels.first?.level else { throw .unitLevelNotDeclared }
        let sheet = SampleSheet(unitLevel: level, rows: rows)
        try validate(sheet)
        return sheet
    }

    static func columnIndices(_ header: [String]) throws(SampleSheetError) -> [Column: Int] {
        var found: [Column: Int] = [:]
        for (index, name) in header.enumerated() {
            let key = name.lowercased().filter { !" _-".contains($0) }
            guard let column = Column.allCases.first(where: { $0.aliases.contains(key) }) else { continue }
            guard found[column] == nil else { throw .duplicateColumn(name: column.label) }
            found[column] = index
        }
        for column in [Column.spectrum, .specimen, .batch, .condition] where found[column] == nil {
            throw .missingColumn(name: column.label, accepted: column.aliases)
        }
        return found
    }

    /// Checks the nesting the analysis relies on: each spectrum once, each
    /// specimen in one batch, condition and pair, and with batch as the unit each
    /// batch in one condition and pair.
    static func validate(_ sheet: SampleSheet) throws(SampleSheetError) {
        func firstConflict<Key: Hashable>(
            _ key: (SampleSheetRow) -> Key, _ value: (SampleSheetRow) -> String?
        ) -> (key: Key, lines: [Int])? {
            var seen: [Key: SampleSheetRow] = [:]
            for row in sheet.rows {
                if let first = seen[key(row)] {
                    if value(first) != value(row) { return (key(row), [first.line, row.line]) }
                } else {
                    seen[key(row)] = row
                }
            }
            return nil
        }
        var spectra: [String: Int] = [:]
        for row in sheet.rows {
            if let first = spectra[row.spectrum] { throw .duplicateSpectrum(name: row.spectrum, lines: [first, row.line]) }
            spectra[row.spectrum] = row.line
        }
        var replicates: [String: Int] = [:]
        for row in sheet.rows {
            let key = "\(row.specimen)\u{1F}\(row.technicalReplicate)"
            if let first = replicates[key] {
                throw .duplicateTechnicalReplicate(specimen: row.specimen, replicate: row.technicalReplicate, lines: [first, row.line])
            }
            replicates[key] = row.line
        }
        for (column, value) in [("batch", { (r: SampleSheetRow) in Optional(r.batch) }), ("condition", { Optional($0.condition) }), ("pair ID", { $0.pairID })] {
            if let conflict = firstConflict({ $0.specimen }, value) {
                throw .inconsistentSpecimen(specimen: conflict.key, column: column, lines: conflict.lines)
            }
        }
        if sheet.unitLevel == .batch {
            for (column, value) in [("condition", { (r: SampleSheetRow) in Optional(r.condition) }), ("pair ID", { $0.pairID })] {
                if let conflict = firstConflict({ $0.batch }, value) {
                    throw .inconsistentBatch(batch: conflict.key, column: column, lines: conflict.lines)
                }
            }
        }
        // One unit per condition in each pair.
        var pairs: [String: (unit: DesignUnitID, line: Int)] = [:]
        for row in sheet.rows {
            guard let pair = row.pairID else { continue }
            let key = "\(pair)\u{1F}\(row.condition)"
            let unit = row.unit(at: sheet.unitLevel)
            if let first = pairs[key], first.unit != unit {
                throw .duplicatePair(pairID: pair, condition: row.condition, lines: [first.line, row.line])
            }
            pairs[key] = pairs[key] ?? (unit, row.line)
        }
    }
}
