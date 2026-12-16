// Ported in part from brukeropus (https://github.com/joshduran/brukeropus),
// brukeropus/file/parse.py, block.py and data.py, version 1.4.3.
// Copyright (c) 2024 joshduran. MIT License; see NOTICE at the repo root.

import Foundation

/// A decoded Bruker OPUS file: every spectrum block it holds, the one SpectrumKit
/// imports by default, and the measurement metadata.
public struct BrukerOPUSFile: Sendable, Hashable {
    public struct Block: Sendable, Hashable {
        /// brukeropus's short name: `a` absorbance, `t` transmittance, `r`
        /// reflectance, `sm` sample single channel, `rf` reference single channel,
        /// `a_2` a second absorbance block, and so on.
        public let key: String
        /// What the block holds, such as "Absorbance" or "Sample Spectrum".
        public let label: String
        public let spectrum: Spectrum
        /// True when a fractional transmittance was multiplied by 100.
        public let scaledToPercent: Bool
    }

    /// Spectral blocks in file order. Interferograms and phase blocks are left out.
    public let blocks: [Block]
    /// The block to import: the processed result (absorbance first, then
    /// transmittance, reflectance and the other result types), or the sample single
    /// channel when the file holds no result.
    public let primary: Block
    /// Keys are listed on ``BrukerOPUSReader``.
    public let metadata: [String: String]
}

public enum BrukerOPUSError: Error, Equatable, Sendable {
    /// The file does not start with the OPUS magic number.
    case notOPUS
    /// The directory or a block runs past the end of the file.
    case truncated(offset: Int)
    /// No data block with a matching data-status block holds a spectrum.
    case noSpectrum
    /// The chosen block's x axis is in a unit ``XUnit`` does not cover.
    case unsupportedXUnit(String)
    case invalidSpectrum(SpectrumError)
}

/// Decodes Bruker OPUS files (`.0`, `.1`, `.001`, ...).
///
/// Layout, as documented by brukeropus and confirmed on the samples in
/// `TestData/spectra/bruker-opus/`:
/// - Bytes 0–3 are `0A 0A FE FE`. A `Float64` version follows, then `Int32`s: the
///   directory offset (byte 12), its capacity and the block count.
/// - Directory entries are three `Int32`s: a packed block type, the block size in
///   4-byte words and the block's byte offset. An offset of 0 ends the list.
/// - The block type packs six fields (low bits first): complex part (2 bits),
///   sample/reference channel (2), parameter kind (6), data type (7), derivative (2)
///   and extended kind (3). Parameter kind 0 with a data type is a data block; kind
///   1 is that data block's data-status parameters.
/// - Parameter blocks are a run of entries: a 3-letter name and NUL, an `Int16`
///   value type (0 `Int32`, 1 `Float64`, otherwise text), an `Int16` size in
///   2-byte words, then the value. `END` closes the block.
/// - Data blocks are `Float32` arrays. The data status gives the point count
///   (`NPT`), first and last x (`FXV`, `LXV`), y scale (`CSF`) and x unit (`DXU`).
///   X runs evenly from `FXV` to `LXV`; y is the first `NPT` values times `CSF`.
///   Compact blocks keep their values at the end.
/// - Data and status blocks are paired by type. When several share a type (two
///   absorbance blocks), brukeropus's tie-break is used: the status whose `MNY` and
///   `MXY` match the data, then one not already paired. Each status pairs with one
///   data block at most, and a directory entry repeating an earlier data block's
///   byte range is skipped.
/// - The spectra decoded from a file must together fit in its bytes once (as in the
///   SPC and OMNIC readers), so directory entries that overlap or point at the same
///   data cannot multiply a small file into a huge allocation; such a file is
///   ``BrukerOPUSError/truncated(offset:)``. The `MNY`/`MXY` tie-break reads under
///   the same limit.
///
/// X units: `WN` is ``XUnit/wavenumber``, `MI` micrometres. Absorbance blocks are
/// ``YUnit/absorbance``; transmittance blocks are ``YUnit/transmittancePercent``,
/// scaled by 100 when stored as a fraction; everything else is arbitrary.
///
/// Metadata keys (omitted when absent): `opus_version`, `blocks` (every data key),
/// `imported_block`, `imported_block_label`, `y_scaled_to_percent`, and from the
/// sample's parameter blocks `sample_name` (SNM), `sample_form` (SFM), `operator`
/// (CNM), `instrument` (INS), `instrument_serial` (SRN), `resolution` (RES),
/// `sample_scans` (NSS), `background_scans` (NSR), `apodization` (APF),
/// `phase_correction` (PHZ), `zero_filling` (ZFF), `beamsplitter` (BMS), `source`
/// (SRC), `detector` (DTC), `aperture` (APT), `accessory` (ACC), `laser_wavenumber`
/// (LWN), `measurement_mode` (AQM), `x_units` (DXU), `y_units` (DYU), `date` (DAT),
/// `time` (TIM), `history` (the file log text).
public enum BrukerOPUSReader {
    /// OPUS files are numbered (`.0`, `.1`, `.001`), so there is no fixed extension.
    /// True for an all-digit extension.
    public static func isOPUSExtension(_ ext: String) -> Bool {
        !ext.isEmpty && ext.allSatisfy(\.isASCII) && ext.allSatisfy(\.isNumber)
    }

    public static func canRead(_ data: Data) -> Bool {
        data.prefix(4).elementsEqual(magic)
    }

    /// - Parameter name: the spectra's display name, usually the file name without
    ///   its extension. Blocks other than the primary get their label appended.
    public static func read(_ data: Data, name: String) throws(BrukerOPUSError) -> BrukerOPUSFile {
        try read(bytes: [UInt8](data), name: name)
    }

    public static func read(bytes: [UInt8], name: String) throws(BrukerOPUSError) -> BrukerOPUSFile {
        guard bytes.count >= 24, bytes.prefix(4).elementsEqual(magic) else { throw .notOPUS }
        let reader = BinaryReader(bytes: bytes)
        do {
            return try decode(reader, name: name)
        } catch let error as BrukerOPUSError {
            throw error
        } catch let error as BinaryReader.OutOfBounds {
            throw .truncated(offset: error.offset)
        } catch {
            throw .notOPUS
        }
    }

    // MARK: - Decoding

    private static func decode(_ reader: BinaryReader, name: String) throws -> BrukerOPUSFile {
        let version = try reader.double(at: 4)
        let directoryOffset = Int(try reader.int32(at: 12))
        let blockCount = Int(try reader.int32(at: 20))

        var entries: [Entry] = []
        var dataRanges = Set<Range<Int>>()
        for index in 0..<max(0, blockCount) {
            let at = directoryOffset + index * 12
            let typeCode = try reader.uint32(at: at)
            let size = Int(try reader.int32(at: at + 4)) * 4
            let start = Int(try reader.int32(at: at + 8))
            guard start > 0 else { break }
            // A block that claims to run past the end is clipped, as brukeropus's
            // byte slicing does; real files sometimes overstate the last block.
            guard start < reader.count else { continue }
            let entry = Entry(type: BlockType(typeCode), range: start..<min(start + max(0, size), reader.count))
            // The same data bytes listed twice would decode twice; keep the first listing.
            if entry.type.isData, !dataRanges.insert(entry.range).inserted { continue }
            entries.append(entry)
        }

        var statusBlocks: [(entry: Entry, params: [String: ParamValue])] = []
        var sampleParams: [String: ParamValue] = [:]
        var history: String?
        for entry in entries {
            if entry.type.isDataStatus {
                statusBlocks.append((entry, try parameters(reader, in: entry.range)))
            } else if entry.type.isFileLog {
                history = fileLog(reader, in: entry.range)
            } else if entry.type.isParameters, !entry.type.isReferenceParameters {
                // Sample, instrument, acquisition, optics and origin parameters.
                // Earlier blocks win, matching brukeropus's single-dictionary merge.
                sampleParams.merge(try parameters(reader, in: entry.range)) { current, _ in current }
            }
        }

        let pairs = try pair(entries.filter(\.type.isData), with: statusBlocks, reader: reader)

        var decoded: [Decoded] = []
        // Bytes of Float32 data the decoded spectra may take in all: the file's own size.
        var budget = reader.count
        for (data, status) in pairs {
            guard data.type.isSpectral else { continue }
            let npt = status["NPT"]?.int ?? 0
            let first = status["FXV"]?.double ?? 0
            let last = status["LXV"]?.double ?? 0
            let scale = Float(status["CSF"]?.double ?? 1)
            guard npt > 0, npt <= data.range.count / 4 else { continue }
            // Checked before either array is built.
            budget -= npt * 4
            guard budget >= 0 else { throw BrukerOPUSError.truncated(offset: data.range.lowerBound) }
            let offset = data.sampleOffset(count: npt)
            // CSF multiplies the Float32 values in Float32, as NumPy does in brukeropus.
            let y = try reader.floats(at: offset, count: npt).map { Double(scale * Float($0)) }
            decoded.append(Decoded(
                key: data.type.dataKey, type: data.type,
                x: linearlySpaced(from: first, to: last, count: npt), y: y, status: status
            ))
        }
        // Repeated keys: brukeropus walks the blocks from the end of the file, so the
        // last-written block keeps the plain key and earlier ones get `_2`, `_3`.
        var seen: [String: Int] = [:]
        for index in decoded.indices.reversed() {
            seen[decoded[index].key, default: 0] += 1
            if let count = seen[decoded[index].key], count > 1 { decoded[index].key += "_\(count)" }
        }
        guard !decoded.isEmpty else { throw BrukerOPUSError.noSpectrum }

        var blocks: [BrukerOPUSFile.Block] = []
        var primaryIndex: Int?
        var bestRank = Int.max
        var unsupported: String?
        for item in decoded {
            let dxu = item.status["DXU"]?.text ?? ""
            guard let xUnit = xUnit(forDXU: dxu) else {
                unsupported = unsupported ?? dxu
                continue
            }
            let yUnit = yUnit(for: item.type)
            var y = item.y
            var scaled = false
            if yUnit == .transmittancePercent {
                (y, scaled) = transmittanceAsPercent(y)
            }
            do throws(SpectrumError) {
                let spectrum = try Spectrum(name: name, xValues: item.x, yValues: y, xUnit: xUnit, yUnit: yUnit)
                blocks.append(.init(key: item.key, label: item.type.label, spectrum: spectrum, scaledToPercent: scaled))
            } catch {
                throw BrukerOPUSError.invalidSpectrum(error)
            }
            let rank = primaryRank(of: item.key)
            if rank < bestRank {
                bestRank = rank
                primaryIndex = blocks.count - 1
            }
        }
        guard let primaryIndex else {
            if let unsupported { throw BrukerOPUSError.unsupportedXUnit(unsupported) }
            throw BrukerOPUSError.noSpectrum
        }
        // Only the primary keeps the bare file name; the others say what they are.
        blocks = blocks.enumerated().map { index, block in
            guard index != primaryIndex else { return block }
            var spectrum = block.spectrum
            spectrum.name = "\(name) (\(block.label), \(block.key))"
            return .init(key: block.key, label: block.label, spectrum: spectrum, scaledToPercent: block.scaledToPercent)
        }
        let primary = blocks[primaryIndex]

        var metadata: [String: String] = [:]
        metadata["opus_version"] = "\(version)"
        metadata["blocks"] = decoded.map(\.key).joined(separator: ",")
        metadata["imported_block"] = primary.key
        metadata["imported_block_label"] = primary.label
        if primary.scaledToPercent { metadata["y_scaled_to_percent"] = "true" }
        for (code, key) in parameterKeys {
            if let value = sampleParams[code]?.text, !value.isEmpty { metadata[key] = value }
        }
        if let status = decoded.first(where: { $0.key == primary.key })?.status {
            for (code, key) in statusKeys {
                if let value = status[code]?.text, !value.isEmpty { metadata[key] = value }
            }
        }
        if let history, !history.isEmpty { metadata["history"] = history }

        return BrukerOPUSFile(blocks: blocks, primary: primary, metadata: metadata)
    }

    private struct Decoded {
        var key: String
        let type: BlockType
        let x: [Double]
        let y: [Double]
        let status: [String: ParamValue]
    }

    // MARK: - Pairing

    private static func pair(
        _ data: [Entry], with statuses: [(entry: Entry, params: [String: ParamValue])], reader: BinaryReader
    ) throws -> [(data: Entry, status: [String: ParamValue])] {
        var statusesByType: [BlockType.StatusKey: [Int]] = [:]
        for index in statuses.indices { statusesByType[statuses[index].entry.type.statusKey, default: []].append(index) }
        var single: [(Entry, Int)] = []
        var multiple: [(Entry, [Int])] = []
        for block in data {
            let matches = statusesByType[block.type.statusKey] ?? []
            if matches.count == 1 { single.append((block, matches[0])) } else if matches.count > 1 { multiple.append((block, matches)) }
        }
        // Each status pairs once: a later data block whose only match is taken is left out.
        var used = Set<Int>()
        var paired: [(Entry, Int)] = []
        for (block, status) in single where used.insert(status).inserted { paired.append((block, status)) }
        // Tie-break 1: the status whose MNY/MXY equal the scaled data's minimum and maximum.
        var scanBudget = reader.count
        var stillMultiple: [(Entry, [Int])] = []
        for (block, matches) in multiple {
            let candidates = matches.filter { !used.contains($0) }
            let byValue = try valuesMatch(block, candidates, statuses, reader: reader, budget: &scanBudget)
            if byValue.count == 1 {
                used.insert(byValue[0])
                paired.append((block, byValue[0]))
            } else {
                stillMultiple.append((block, byValue))
            }
        }
        // Tie-break 2: drop statuses already paired.
        for (block, matches) in stillMultiple {
            let unused = matches.filter { !used.contains($0) }
            if unused.count == 1, used.insert(unused[0]).inserted { paired.append((block, unused[0])) }
        }
        return paired
            .filter { block, status in (statuses[status].params["NPT"]?.int ?? 0) <= block.range.count / 4 }
            .sorted { $0.0.range.lowerBound < $1.0.range.lowerBound }
            .map { ($0.0, statuses[$0.1].params) }
    }

    /// The candidates whose MNY/MXY equal the scaled minimum and maximum of the
    /// block's effective NPT values (a compact block's tail, otherwise its prefix);
    /// a status without them (or with an NPT the block
    /// cannot hold) is kept, as brukeropus does. One read of the block serves every
    /// candidate, and its bytes count against `budget`, so overlapping directory
    /// entries cannot make pairing re-read the file without end.
    private static func valuesMatch(
        _ block: Entry, _ candidates: [Int], _ statuses: [(entry: Entry, params: [String: ParamValue])],
        reader: BinaryReader, budget: inout Int
    ) throws -> [Int] {
        var checks: [(index: Int, npt: Int, scale: Float, mny: Double, mxy: Double)] = []
        var kept = Set<Int>()
        for index in candidates {
            let status = statuses[index].params
            guard let npt = status["NPT"]?.int, let mny = status["MNY"]?.double, let mxy = status["MXY"]?.double,
                  npt > 0, npt <= block.range.count / 4 else {
                kept.insert(index)
                continue
            }
            checks.append((index, npt, Float(status["CSF"]?.double ?? 1), mny, mxy))
        }
        if let longest = checks.map(\.npt).max() {
            budget -= longest * 4
            guard budget >= 0 else { throw BrukerOPUSError.truncated(offset: block.range.lowerBound) }
            let raw = try reader.floats(at: block.sampleOffset(count: longest), count: longest)
            // Prefix extrema for normal blocks, suffix extrema for compact blocks.
            // Each candidate's NPT uses the same sample window as decoding, while
            // all candidates still share this one budgeted read.
            let counts = Set(checks.map(\.npt))
            var extremes: [Int: (low: Double, high: Double)] = [:]
            let first = block.type.isCompact ? raw[raw.count - 1] : raw[0]
            var low = first, high = first
            for offset in raw.indices {
                let value = raw[block.type.isCompact ? raw.count - 1 - offset : offset]
                if value < low { low = value }
                if high < value { high = value }
                if counts.contains(offset + 1) { extremes[offset + 1] = (low, high) }
            }
            for check in checks {
                guard let (low, high) = extremes[check.npt] else { continue }
                // Float32 scaling keeps the order of the values, or reverses it when negative.
                let ends = (Double(check.scale * Float(low)), Double(check.scale * Float(high)))
                let (minimum, maximum) = check.scale < 0 ? (ends.1, ends.0) : ends
                if minimum == check.mny && maximum == check.mxy { kept.insert(check.index) }
            }
        }
        return candidates.filter(kept.contains)
    }

    // MARK: - Parameters and text

    enum ParamValue: Hashable {
        case int(Int)
        case double(Double)
        case text(String)

        var int: Int? {
            switch self {
            case let .int(value): value
            case let .double(value): Int(exactly: value)
            case .text: nil
            }
        }

        var double: Double? {
            switch self {
            case let .int(value): Double(value)
            case let .double(value): value
            case .text: nil
            }
        }

        var text: String {
            switch self {
            case let .int(value): "\(value)"
            case let .double(value): "\(value)"
            case let .text(value): value
            }
        }
    }

    static func parameters(_ reader: BinaryReader, in range: Range<Int>) throws(BinaryReader.OutOfBounds) -> [String: ParamValue] {
        var values: [String: ParamValue] = [:]
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound {
            let name = BinaryReader.decodeText(try reader.slice(offset, length: 3))
            if name == "END" { break }
            let type = try reader.int16(at: offset + 4)
            let size = Int(try reader.int16(at: offset + 6)) * 2
            guard size >= 0, offset + 8 + size <= range.upperBound else { break }
            var value: ParamValue?
            switch type {
            case 0:
                if size >= 4 { value = .int(Int(try reader.int32(at: offset + 8))) }
            case 1:
                if size >= 8 { value = .double(try reader.double(at: offset + 8)) }
            default:
                value = .text(try reader.string(at: offset + 8, length: size))
            }
            if let value, values[name] == nil { values[name] = value }
            offset += 8 + size
        }
        return values
    }

    /// The history block: NUL-separated text entries.
    private static func fileLog(_ reader: BinaryReader, in range: Range<Int>) -> String {
        reader.bytes[range].split(separator: 0)
            .map { BinaryReader.decodeText($0) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    // MARK: - Units and choice

    static func xUnit(forDXU dxu: String) -> XUnit? {
        switch dxu.uppercased() {
        case "WN": .wavenumber
        case "MI": .wavelengthMicrometers
        default: nil
        }
    }

    static func yUnit(for type: BlockType) -> YUnit {
        guard type.derivative == 0 else { return .arbitrary }
        return switch type.dataType {
        case 4: .absorbance
        case 5: .transmittancePercent
        case 6: .kubelkaMunk
        default: .arbitrary
        }
    }

    /// Result spectra first (absorbance, transmittance, reflectance, ...), then
    /// derivative result spectra (`a_d1`, `t_d1`, ...), then the sample single
    /// channel, then anything else. Lower is preferred.
    private static func primaryRank(of key: String) -> Int {
        let resultOrder = ["a", "t", "r", "atr", "km", "logr", "ra", "e", "pas", "tr", "aria", "arit", "pw"]
        if let index = resultOrder.firstIndex(of: key) {
            return index
        }
        if let marker = key.range(of: "_d"),
           let baseIndex = resultOrder.firstIndex(of: String(key[..<marker.lowerBound])) {
            let suffix = key[marker.upperBound...]
            let order = Int(suffix) ?? (Int(suffix.prefix(while: \.isNumber)) ?? 9) + 10
            return resultOrder.count + order * resultOrder.count + baseIndex
        }
        let smRank = resultOrder.count * 25
        if key == "sm" { return smRank }
        if key.hasPrefix("rf") { return smRank + 2 }
        return smRank + 1
    }

    private static let parameterKeys: [(String, String)] = [
        ("SNM", "sample_name"), ("SFM", "sample_form"), ("CNM", "operator"), ("INS", "instrument"),
        ("SRN", "instrument_serial"), ("RES", "resolution"), ("NSS", "sample_scans"),
        ("NSR", "background_scans"), ("APF", "apodization"), ("PHZ", "phase_correction"),
        ("ZFF", "zero_filling"), ("BMS", "beamsplitter"), ("SRC", "source"), ("DTC", "detector"),
        ("APT", "aperture"), ("ACC", "accessory"), ("LWN", "laser_wavenumber"), ("AQM", "measurement_mode"),
    ]

    private static let statusKeys: [(String, String)] = [
        ("DXU", "x_units"), ("DYU", "y_units"), ("DAT", "date"), ("TIM", "time"),
    ]

    private static let magic: [UInt8] = [0x0A, 0x0A, 0xFE, 0xFE]

    struct Entry {
        let type: BlockType
        let range: Range<Int>

        /// Call only after bounding `count` by the number of floats in `range`.
        func sampleOffset(count: Int) -> Int {
            type.isCompact ? range.upperBound - count * 4 : range.lowerBound
        }
    }

    /// The six packed fields of a directory type code.
    struct BlockType: Hashable {
        let complex: Int
        let channel: Int
        let parameterKind: Int
        let dataCode: Int
        let derivative: Int
        let extended: Int

        init(_ code: UInt32) {
            complex = Int(code & 0x3)
            channel = Int((code >> 2) & 0x3)
            parameterKind = Int((code >> 4) & 0x3F)
            dataCode = Int((code >> 10) & 0x7F)
            derivative = Int((code >> 17) & 0x3)
            extended = Int((code >> 19) & 0x7)
        }

        /// The data type without the extra-channel count packed above it.
        var dataType: Int { dataCode % 32 }
        var channels: Int { dataCode / 32 + 1 }

        var isDataStatus: Bool { parameterKind == 1 }
        var isParameters: Bool { parameterKind > 0 }
        var isReferenceParameters: Bool { parameterKind > 1 && channel == 2 }
        var isFileLog: Bool { self == BlockType(complex: 0, channel: 0, parameterKind: 0, dataCode: 0, derivative: 0, extended: 5) }
        var isData: Bool { parameterKind == 0 && dataCode != 0 && dataCode != 13 && extended != 2 && extended != 5 }
        var isCompact: Bool { extended == 4 }

        /// A spectrum on a wavenumber-like axis: not an interferogram, phase,
        /// trace, chromatogram series or directory.
        var isSpectral: Bool { ![2, 3, 7, 8, 9, 13].contains(dataType) && complex != 2 }

        /// The fields a data block and its data-status block share.
        struct StatusKey: Hashable {
            let complex, channel, dataCode, derivative, extended: Int
        }

        var statusKey: StatusKey {
            StatusKey(complex: complex, channel: channel, dataCode: dataCode, derivative: derivative, extended: extended)
        }

        var dataKey: String {
            var key = Self.abbreviations[dataType] ?? "_\(dataCode)"
            switch channel {
            case 1: key += "sm"
            case 2: key += "rf"
            default: break
            }
            if channels > 1 { key += "_\(channels)ch" }
            if derivative != 0 { key += "_d\(derivative)" }
            if extended == 4 { key += "_c" }
            return key
        }

        var label: String {
            var parts: [String] = []
            if channel == 1 { parts.append("Sample") } else if channel == 2 { parts.append("Reference") }
            if let name = Self.names[dataType] { parts.append(name) }
            if derivative == 1 { parts.append("First Derivative") } else if derivative == 2 { parts.append("Second Derivative") }
            return parts.isEmpty ? "Data" : parts.joined(separator: " ")
        }

        private init(complex: Int, channel: Int, parameterKind: Int, dataCode: Int, derivative: Int, extended: Int) {
            self.complex = complex
            self.channel = channel
            self.parameterKind = parameterKind
            self.dataCode = dataCode
            self.derivative = derivative
            self.extended = extended
        }

        private static let abbreviations: [Int: String] = [
            0: "", 1: "", 2: "ig", 3: "ph", 4: "a", 5: "t", 6: "km", 7: "tr", 8: "gcig", 9: "gcsc",
            10: "ra", 11: "e", 12: "r", 13: "dir", 14: "pw", 15: "logr", 16: "atr", 17: "pas",
            18: "arit", 19: "aria", 22: "match",
        ]

        private static let names: [Int: String] = [
            1: "Spectrum", 2: "Interferogram", 3: "Phase", 4: "Absorbance", 5: "Transmittance",
            6: "Kubelka-Munk", 7: "Trace", 10: "Raman", 11: "Emission", 12: "Reflectance",
            14: "Power", 15: "log Reflectance", 16: "ATR", 17: "Photoacoustic",
            18: "Arithmetic (transmittance-like)", 19: "Arithmetic (absorbance-like)", 22: "Match",
        ]
    }
}
