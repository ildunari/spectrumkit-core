// Ported in part from specio (https://github.com/paris-saclay-cds/specio),
// specio/plugins/sp.py at 6a440c81da851f446bc619f8744e6d7dc9d9fb6c.
// Copyright (c) 2017, Guillaume Lemaitre. BSD-3-Clause; see NOTICE at the repo root.

import Foundation

/// A decoded PerkinElmer `.sp` file: the spectrum plus the metadata the file
/// carries, as strings ready to store on the project's source-file record.
public struct PerkinElmerSPFile: Sendable, Hashable {
    public let spectrum: Spectrum
    /// Keys are listed on ``PerkinElmerSPReader``. Values are kept as text so they can
    /// be shown and saved without knowing every field's type.
    public let metadata: [String: String]
}

public enum PerkinElmerSPError: Error, Equatable, Sendable {
    /// The file does not start with the `PEPE` signature.
    case notPerkinElmerSP
    /// A block or value runs past the end of the file.
    case truncated(offset: Int)
    /// No top-level data-set block (ID 120) was found.
    case missingDataSet
    /// A member the spectrum cannot be built without is absent.
    case missingMember(String)
    /// A member is present but holds a value of an unexpected type.
    case unexpectedValueType(member: String, tag: UInt16)
    /// The declared point count disagrees with the number of stored values.
    case pointCountMismatch(declared: Int, stored: Int)
    /// The x-axis label is not one of the units ``XUnit`` covers.
    case unsupportedXUnit(String)
    case invalidSpectrum(SpectrumError)
}

/// Decodes PerkinElmer `.sp` files (the "PEPE" block format written by
/// Spectrum, Spectrum One and related software).
///
/// Layout, as documented by specio and confirmed on its sample file:
/// - 4 bytes `PEPE`, then a 40-byte description such as
///   "2D constant interval DataSet file".
/// - A tree of blocks. Each block is a little-endian `UInt16` ID, an `Int32`
///   payload size and the payload. A payload is either more blocks or a typed
///   value whose 2-byte type tag has `0x75` as its high byte.
/// - The top-level block 120 holds the data set. Its members give the x range
///   (first and last x, 35698), the point count (35701), axis labels (35703,
///   35704) and the y values as `Float64` (35708). The x values are evenly spaced
///   from the first to the last x, exactly as specio rebuilds them.
/// - Member 35711 holds the history. specio reads instrument details from the
///   first block 122 inside it by position; this port does the same, so those
///   keys are only as reliable as specio's positional reading.
///
/// Metadata keys: `description`, `name`, `alias`, `file_path`, `x_label`,
/// `y_label`, `min_wavelength`/`max_wavelength` (first and last x, specio's names),
/// `min_absolute`/`max_absolute`, `wavelength_step`, `n_points`, `data_type`,
/// `x_unit_type`, `y_unit_type`, `sampling_method`, `file_type`, and from the
/// history `analyst`, `date`, `image_name`, `instrument_model`,
/// `instrument_serial_number`, `instrument_software_version`, `accumulations`,
/// `detector`, `source`, `beam_splitter`, `apodization`, `spectrum_type`,
/// `beam_type`, `phase_correction`, `ir_accessory`, `igram_type`,
/// `scan_direction`, `background_scans`. Keys are omitted when the file lacks them.
public enum PerkinElmerSPReader {
    public static let fileExtension = "sp"

    /// True when the bytes start with the `PEPE` signature.
    public static func canRead(_ data: Data) -> Bool {
        data.prefix(4).elementsEqual(signature)
    }

    /// Decodes a whole `.sp` file.
    /// - Parameter name: the spectrum's display name, usually the file name without
    ///   its extension. When nil, the data set's own alias or name is used.
    public static func read(_ data: Data, name: String? = nil) throws(PerkinElmerSPError) -> PerkinElmerSPFile {
        try read(bytes: [UInt8](data), name: name)
    }

    public static func read(bytes: [UInt8], name: String? = nil) throws(PerkinElmerSPError) -> PerkinElmerSPFile {
        let reader = SPByteReader(bytes: bytes)
        guard bytes.count >= headerLength, bytes.prefix(4).elementsEqual(signature) else {
            throw .notPerkinElmerSP
        }

        var metadata: [String: String] = [:]
        let description = try reader.string(at: 4, length: 40)
        metadata["description"] = description.trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))

        let topLevel = try blocks(in: headerLength..<bytes.count, reader: reader)
        guard let dataSet = topLevel.first(where: { $0.id == BlockID.dataSet }) else {
            throw .missingDataSet
        }

        var range: (first: Double, last: Double)?
        var declaredCount: Int?
        var yValues: [Double]?

        // Some writers store a wrong size on members after the data (35714, a
        // vendor accessory table, overstates its size by 4 bytes in real files), so
        // the walk falls out of step there. Keep the members read before that point.
        let (members, stoppedAt) = try memberBlocks(in: dataSet.payload, reader: reader)
        for member in members {
            if member.id == BlockID.history {
                // History is optional detail; a malformed history must not stop the import.
                if let instrument = try? historyMetadata(in: member, reader: reader) {
                    metadata.merge(instrument) { current, _ in current }
                }
                continue
            }
            guard let key = memberKeys[member.id] else { continue }
            let value = try SPValue(block: member, reader: reader)

            switch member.id {
            case BlockID.abscissaRange:
                guard case let .doublePair(first, last) = value else {
                    throw .unexpectedValueType(member: key, tag: value.tag)
                }
                range = (first, last)
                metadata["min_wavelength"] = "\(first)"
                metadata["max_wavelength"] = "\(last)"
            case BlockID.ordinateRange:
                if case let .doublePair(low, high) = value {
                    metadata["min_absolute"] = "\(low)"
                    metadata["max_absolute"] = "\(high)"
                }
            case BlockID.pointCount:
                guard let count = value.integer, count >= 0 else {
                    throw .unexpectedValueType(member: key, tag: value.tag)
                }
                declaredCount = count
                metadata[key] = "\(count)"
            case BlockID.data:
                guard case let .doubles(values) = value else {
                    throw .unexpectedValueType(member: key, tag: value.tag)
                }
                yValues = values
            default:
                if let text = value.text { metadata[key] = text }
            }
        }

        if let stoppedAt, range == nil || yValues == nil {
            throw .truncated(offset: stoppedAt)
        }
        guard let range else { throw .missingMember("x range (35698)") }
        guard let yValues else { throw .missingMember("data (35708)") }
        if let declaredCount, declaredCount != yValues.count {
            throw .pointCountMismatch(declared: declaredCount, stored: yValues.count)
        }

        let xUnit: XUnit
        if let label = metadata["x_label"] {
            guard let unit = Self.xUnit(forLabel: label) else { throw .unsupportedXUnit(label) }
            xUnit = unit
        } else {
            // PerkinElmer IR files label the axis; if one does not, cm⁻¹ is the IR default.
            xUnit = .wavenumber
        }
        let yUnit = metadata["y_label"].map(Self.yUnit(forLabel:)) ?? .arbitrary

        let spectrumName = name ?? metadata["alias"] ?? metadata["name"] ?? "PerkinElmer spectrum"
        do throws(SpectrumError) {
            let spectrum = try Spectrum(
                name: spectrumName,
                xValues: evenlySpaced(from: range.first, to: range.last, count: yValues.count),
                yValues: yValues,
                xUnit: xUnit,
                yUnit: yUnit
            )
            return PerkinElmerSPFile(spectrum: spectrum, metadata: metadata)
        } catch {
            throw .invalidSpectrum(error)
        }
    }

    /// `count` values from `first` to `last` inclusive, computed like NumPy's
    /// `linspace` (start plus index times step, last value set exactly) so the
    /// x values match specio's to the last bit.
    static func evenlySpaced(from first: Double, to last: Double, count: Int) -> [Double] {
        guard count > 1 else { return count == 1 ? [first] : [] }
        let step = (last - first) / Double(count - 1)
        var values = (0..<count).map { first + Double($0) * step }
        values[count - 1] = last
        return values
    }

    static func xUnit(forLabel label: String) -> XUnit? {
        switch normalized(label) {
        case "cm-1", "cm^-1", "1/cm", "cm⁻¹", "wavenumber", "wavenumbers": .wavenumber
        case "nm", "nanometers", "nanometres": .wavelengthNanometers
        case "um", "µm", "μm", "micrometers", "micrometres", "microns": .wavelengthMicrometers
        case "ev", "electronvolts": .electronVolts
        case "kev", "kiloelectronvolts": .kiloElectronVolts
        case "thz", "terahertz": .terahertz
        default: nil
        }
    }

    static func yUnit(forLabel label: String) -> YUnit {
        switch normalized(label) {
        case "a", "abs", "absorbance": .absorbance
        case "%t", "t%", "%transmittance", "transmittance (%)", "%trans": .transmittancePercent
        case "%r", "r%", "%reflectance", "reflectance (%)", "percent reflectance", "%refl": .reflectancePercent
        case "km", "kubelka-munk", "kubelka–munk", "kubelka munk", "kubelka-munk f(r)": .kubelkaMunk
        default: .arbitrary
        }
    }

    private static func normalized(_ label: String) -> String {
        label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Blocks

    private static let signature: [UInt8] = Array("PEPE".utf8)
    private static let headerLength = 44
    private static let blockHeaderLength = 6
    /// Type tags all have this high byte; specio uses it to tell a value from nested blocks.
    static let typeTagHighByte: UInt8 = 0x75

    enum BlockID {
        static let dataSet: UInt16 = 120
        static let historyInstrument: UInt16 = 122
        static let abscissaRange: UInt16 = 35698
        static let ordinateRange: UInt16 = 35699
        static let pointCount: UInt16 = 35701
        static let data: UInt16 = 35708
        static let history: UInt16 = 35711
    }

    /// Top-level data-set members and the metadata key each is stored under.
    /// Names follow specio where it decodes the member; the rest follow
    /// PerkinElmer's member order (data type 35697 through history 35711).
    /// 35713 holds a short label such as "strip01" in the sample; "alias" is inferred.
    private static let memberKeys: [UInt16: String] = [
        25739: "file_path",
        35697: "data_type",
        35698: "x_range",
        35699: "y_range",
        35700: "wavelength_step",
        35701: "n_points",
        35702: "sampling_method",
        35703: "x_label",
        35704: "y_label",
        35705: "x_unit_type",
        35706: "y_unit_type",
        35707: "file_type",
        35708: "data",
        35709: "name",
        35713: "alias",
    ]

    struct Block {
        let id: UInt16
        let payload: Range<Int>
    }

    /// Splits a byte range into consecutive blocks. Trailing bytes too short to
    /// hold a block header are ignored, as specio does.
    static func blocks(in range: Range<Int>, reader: SPByteReader) throws(PerkinElmerSPError) -> [Block] {
        let (blocks, stoppedAt) = try memberBlocks(in: range, reader: reader)
        if let stoppedAt { throw .truncated(offset: stoppedAt) }
        return blocks
    }

    /// Like ``blocks(in:reader:)``, but stops at the first block whose stated size
    /// runs past `range` instead of throwing, and returns that block's offset.
    static func memberBlocks(in range: Range<Int>, reader: SPByteReader) throws(PerkinElmerSPError) -> (blocks: [Block], stoppedAt: Int?) {
        var result: [Block] = []
        var offset = range.lowerBound
        while range.upperBound - offset >= blockHeaderLength {
            let id = try reader.uint16(at: offset)
            let size = Int(try reader.int32(at: offset + 2))
            let start = offset + blockHeaderLength
            guard size >= 0, size <= range.upperBound - start else {
                return (result, offset)
            }
            result.append(Block(id: id, payload: start..<(start + size)))
            offset = start + size
        }
        return (result, nil)
    }

    static func isContainer(_ block: Block, reader: SPByteReader) -> Bool {
        guard block.payload.count >= blockHeaderLength else { return false }
        return reader.bytes[block.payload.lowerBound + 1] != typeTagHighByte
    }

    // MARK: - History

    /// Finds the first block 122 inside the history, depth first, and reads it
    /// the way specio's `_decode_5104` does.
    static func historyMetadata(in history: Block, reader: SPByteReader) throws(PerkinElmerSPError) -> [String: String] {
        guard let block = try firstBlock(id: BlockID.historyInstrument, inside: history, reader: reader, depth: 0) else {
            return [:]
        }
        let fields = try positionalFields(in: block.payload, reader: reader)
        var metadata: [String: String] = [:]
        for (index, key) in historyKeys where index < fields.count {
            metadata[key] = fields[index]
        }
        return metadata
    }

    private static func firstBlock(id: UInt16, inside parent: Block, reader: SPByteReader, depth: Int) throws(PerkinElmerSPError) -> Block? {
        guard depth < 32, isContainer(parent, reader: reader) else { return nil }
        for child in try blocks(in: parent.payload, reader: reader) {
            if child.id == id { return child }
            if let found = try firstBlock(id: id, inside: child, reader: reader, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    /// specio scans the block byte by byte for string (`#u`) and short (`$u`, `,u`)
    /// values and collects them in order, skipping the 6-byte header of the next
    /// member after `#u` and `$u` values. Field meaning then comes from position.
    static func positionalFields(in range: Range<Int>, reader: SPByteReader) throws(PerkinElmerSPError) -> [String] {
        var fields: [String] = []
        var offset = range.lowerBound
        while offset + 2 < range.upperBound {
            let tag = (reader.bytes[offset], reader.bytes[offset + 1])
            switch tag {
            case (UInt8(ascii: "#"), typeTagHighByte):
                let length = Int(try reader.int16(at: offset + 2))
                guard length >= 0, offset + 4 + length <= range.upperBound else {
                    throw .truncated(offset: offset)
                }
                fields.append(try reader.string(at: offset + 4, length: length))
                offset += 4 + length + 6
            case (UInt8(ascii: "$"), typeTagHighByte):
                fields.append("\(try reader.int16(at: offset + 2))")
                offset += 4 + 6
            case (UInt8(ascii: ","), typeTagHighByte):
                fields.append("\(try reader.int16(at: offset + 2))")
                offset += 4
            default:
                offset += 1
            }
        }
        return fields
    }

    private static let historyKeys: [(Int, String)] = [
        (0, "analyst"), (2, "date"), (4, "image_name"), (5, "instrument_model"),
        (6, "instrument_serial_number"), (7, "instrument_software_version"),
        (9, "accumulations"), (11, "detector"), (12, "source"), (13, "beam_splitter"),
        (15, "apodization"), (16, "spectrum_type"), (17, "beam_type"),
        (20, "phase_correction"), (26, "ir_accessory"), (28, "igram_type"),
        (29, "scan_direction"), (32, "background_scans"),
    ]
}

/// One typed member value. The type tag is the payload's first two bytes.
enum SPValue {
    case int16(Int16)
    case int32(Int32)
    case double(Double)
    case doublePair(Double, Double)
    case string(String)
    case doubles([Double])
    case other(tag: UInt16)

    enum Tag {
        static let short: UInt16 = 29973
        static let doubleArray: UInt16 = 29974
        static let double: UInt16 = 29979
        static let doublePair: UInt16 = 29981
        static let string: UInt16 = 29987
        static let int32: UInt16 = 29995
        static let shortAlt: UInt16 = 29996
        static let shortAlt2: UInt16 = 29999
    }

    init(block: PerkinElmerSPReader.Block, reader: SPByteReader) throws(PerkinElmerSPError) {
        let start = block.payload.lowerBound
        guard block.payload.count >= 2 else { throw .truncated(offset: start) }
        let tag = try reader.uint16(at: start)
        let body = start + 2
        let end = block.payload.upperBound

        func need(_ length: Int) throws(PerkinElmerSPError) {
            guard body + length <= end else { throw .truncated(offset: body) }
        }

        switch tag {
        case Tag.short, Tag.shortAlt, Tag.shortAlt2:
            try need(2)
            self = .int16(try reader.int16(at: body))
        case Tag.int32:
            try need(4)
            self = .int32(try reader.int32(at: body))
        case Tag.double:
            try need(8)
            self = .double(try reader.double(at: body))
        case Tag.doublePair:
            try need(16)
            self = .doublePair(try reader.double(at: body), try reader.double(at: body + 8))
        case Tag.string:
            try need(2)
            let length = Int(try reader.uint16(at: body))
            try need(2 + length)
            self = .string(try reader.string(at: body + 2, length: length))
        case Tag.doubleArray:
            try need(4)
            let byteCount = Int(try reader.uint32(at: body))
            try need(4 + byteCount)
            let first = body + 4
            var values: [Double] = []
            values.reserveCapacity(byteCount / 8)
            for index in 0..<(byteCount / 8) {
                values.append(try reader.double(at: first + index * 8))
            }
            self = .doubles(values)
        default:
            self = .other(tag: tag)
        }
    }

    var tag: UInt16 {
        switch self {
        case .int16: Tag.short
        case .int32: Tag.int32
        case .double: Tag.double
        case .doublePair: Tag.doublePair
        case .string: Tag.string
        case .doubles: Tag.doubleArray
        case let .other(tag): tag
        }
    }

    var integer: Int? {
        switch self {
        case let .int16(value): Int(value)
        case let .int32(value): Int(value)
        default: nil
        }
    }

    var text: String? {
        switch self {
        case let .int16(value): "\(value)"
        case let .int32(value): "\(value)"
        case let .double(value): "\(value)"
        case let .doublePair(first, second): "\(first), \(second)"
        case let .string(value): value
        case .doubles, .other: nil
        }
    }
}
