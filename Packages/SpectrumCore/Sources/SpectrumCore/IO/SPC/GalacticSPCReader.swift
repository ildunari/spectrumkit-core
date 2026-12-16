import Foundation

/// A decoded Galactic/Thermo GRAMS `.spc` file: one spectrum per subfile, plus the
/// file's metadata as text.
public struct GalacticSPCFile: Sendable, Hashable {
    /// One per subfile, in file order. A plain single-spectrum file has one.
    public let spectra: [Spectrum]
    /// Keys are listed on ``GalacticSPCReader``.
    public let metadata: [String: String]
}

public enum GalacticSPCError: Error, Equatable, Sendable {
    /// The second byte is not a known SPC version (0x4B new, 0x4D old).
    case notSPC
    /// Big-endian (0x4C) files; no writer in use today produces them.
    case unsupportedVersion(UInt8)
    /// A header field or data array runs past the end of the file.
    case truncated(offset: Int)
    /// The header says there are no points or no subfiles.
    case noData
    /// The header's point count is not a usable whole number (NaN, infinite,
    /// fractional, negative or beyond what an `Int` holds).
    case invalidPointCount
    /// The x axis is in a unit ``XUnit`` does not cover (time, mass, ...).
    case unsupportedXUnit(String)
    case invalidSpectrum(SpectrumError)
}

/// Decodes Galactic (now Thermo) GRAMS `.spc` files, written by GRAMS, OMNIC, OPUS,
/// Agilent MicroLab, Spectragryph and many Raman and UV-Vis packages.
///
/// Written from the published layout in Galactic's `SPC.H` (the "SPC File Format"
/// note) and checked against spc_spectra 0.4.0 and spc_io 0.2.1 on the samples in
/// `TestData/spectra/galactic-spc/`. No code was taken from either.
///
/// New format (version byte `0x4B`, little-endian, 512-byte header):
/// - Flags at byte 0. `0x01` 16-bit integer y, `0x04` several subfiles, `0x10`
///   ordered z values, `0x20` axis labels in the catalogue text, `0x40` a separate
///   x array per subfile, `0x80` one shared x array after the header.
/// - Without either x-array flag, x runs evenly from `ffirst` to `flast`.
/// - Each subfile is a 32-byte subheader and its y values. Y is `Float32` when the
///   exponent is `0x80`; otherwise integers scaled by 2^(exponent − 32), or
///   2^(exponent − 16) for 16-bit values.
/// - With a separate x array per subfile and a non-zero `fnpts`, `fnpts` is the byte
///   offset of a directory of (offset, size, z) entries, one per subfile.
///
/// Old format (`0x4D`, 256-byte header ending in the first subheader): the point
/// count and x limits are `Float32`, and 32-bit integer y values are stored with
/// their two 16-bit halves swapped.
///
/// Units: x type 1 (cm⁻¹) maps to ``XUnit/wavenumber``, 13 (Raman shift, cm⁻¹) to
/// ``XUnit/ramanShift``, 16 to pixels, 2 to micrometres, 3 to nanometres. Y type 2 is absorbance, 128 transmittance
/// (a fraction is scaled to percent, as in the JCAMP-DX reader); the rest is
/// arbitrary intensity, with the file's own label kept in `y_type`. Active custom
/// labels override each enum independently; an empty custom slot falls back to
/// the enum. Explicit percent transmission is never heuristically rescaled.
///
/// Metadata keys: `format_version` (`new` or `old`), `flags`, `experiment_type`,
/// `x_type`, `y_type`, `z_type`, `subfile_count`, `point_count`, `resolution`,
/// `source_instrument`, `comment`, `axis_labels`, `date`, `method`, `log_text`, and
/// one `log.<key>` entry per `key=value` line of the log block. `y_scaled_to_percent`
/// is `true` when a fractional transmittance was scaled. Keys are omitted when
/// the file leaves them empty.
public enum GalacticSPCReader {
    public static let fileExtension = "spc"

    /// True when the version byte is a known SPC version and the header is binary.
    /// SPC has no signature, so the NUL-byte check keeps a text file whose second
    /// character happens to be "K" or "M" from being taken for one.
    public static func canRead(_ data: Data) -> Bool {
        guard data.count >= oldHeaderLength else { return false }
        let version = data[data.startIndex + 1]
        guard version == Version.new || version == Version.old else { return false }
        return data.prefix(oldHeaderLength).contains(0)
    }

    /// Decodes a whole `.spc` file.
    /// - Parameter name: the spectra's display name, usually the file name without
    ///   its extension. Subfiles after the first get " 2", " 3", ... appended.
    public static func read(_ data: Data, name: String) throws(GalacticSPCError) -> GalacticSPCFile {
        try read(bytes: [UInt8](data), name: name)
    }

    public static func read(bytes: [UInt8], name: String) throws(GalacticSPCError) -> GalacticSPCFile {
        guard bytes.count >= 2 else { throw .notSPC }
        let reader = BinaryReader(bytes: bytes)
        do {
            switch bytes[1] {
            case Version.new: return try readNew(reader, name: name)
            case Version.old: return try readOld(reader, name: name)
            case Version.bigEndian: throw GalacticSPCError.unsupportedVersion(bytes[1])
            default: throw GalacticSPCError.notSPC
            }
        } catch let error as GalacticSPCError {
            throw error
        } catch let error as BinaryReader.OutOfBounds {
            throw .truncated(offset: error.offset)
        } catch {
            throw .notSPC
        }
    }

    // MARK: - New format

    private static func readNew(_ reader: BinaryReader, name: String) throws -> GalacticSPCFile {
        guard reader.count >= newHeaderLength else { throw GalacticSPCError.truncated(offset: reader.count) }
        let flags = Flags(rawValue: try reader.uint8(at: 0))
        let fileExponent = try reader.int8(at: 3)
        let declaredPoints = Int(try reader.int32(at: 4))
        let first = try reader.double(at: 8)
        let last = try reader.double(at: 16)
        let subfileCount = max(1, Int(try reader.int32(at: 24)))
        let xType = try reader.uint8(at: 28)
        let yType = try reader.uint8(at: 29)
        let zType = try reader.uint8(at: 30)
        let logOffset = Int(try reader.int32(at: 248))

        var metadata: [String: String] = ["format_version": "new"]
        metadata["flags"] = String(format: "0x%02X", flags.rawValue)
        metadata["experiment_type"] = experimentTypes[Int(try reader.uint8(at: 2))]
        metadata["x_type"] = xTypeLabel(xType)
        metadata["y_type"] = yTypeLabel(yType)
        if flags.contains(.multiple) { metadata["z_type"] = xTypeLabel(zType) }
        metadata["date"] = packedDate(try reader.uint32(at: 32))
        metadata["resolution"] = nonEmpty(try reader.string(at: 36, length: 9))
        metadata["source_instrument"] = nonEmpty(try reader.string(at: 45, length: 9))
        metadata["comment"] = nonEmpty(try reader.string(at: 88, length: 130))
        metadata["method"] = nonEmpty(try reader.string(at: 264, length: 48))
        let axisLabels = flags.contains(.axisLabels) ? catalogLabels(try reader.slice(218, length: 30)) : []
        if axisLabels.contains(where: { !$0.isEmpty }) { metadata["axis_labels"] = axisLabels.joined(separator: " | ") }
        if logOffset > 0 { metadata.merge(try logMetadata(reader, at: logOffset)) { current, _ in current } }

        let xUnit = try xUnit(for: xType, label: axisLabels.first)

        // Every count below is checked against the bytes the file really holds
        // before an array is built, so a tiny file declaring billions of points is
        // rejected as truncated instead of exhausting memory.
        let minimumYBytes = flags.contains(.sixteenBit) ? 2 : 4
        var curves: [(x: [Double], y: [Double])] = []
        if flags.contains(.xyPerSubfile) {
            // Each subfile carries its own x array, located either by a directory
            // (fnpts is then its offset) or by walking the subfiles in order.
            var offsets: [Int] = []
            if declaredPoints > 0 {
                guard subfileCount <= (reader.count - declaredPoints) / 12 else {
                    throw GalacticSPCError.truncated(offset: declaredPoints)
                }
                for index in 0..<subfileCount {
                    offsets.append(Int(try reader.int32(at: declaredPoints + index * 12)))
                }
            }
            // Directory entries may point anywhere, so the subfiles together must
            // still fit in the file; overlapping entries cannot multiply its data.
            var budget = reader.count - newHeaderLength
            var offset = newHeaderLength
            for index in 0..<subfileCount {
                let start = offsets.isEmpty ? offset : offsets[index]
                let points = Int(try reader.uint32(at: start + 16))
                let needed = subheaderLength + points * (4 + minimumYBytes)
                guard needed <= budget, start <= reader.count - needed else {
                    throw GalacticSPCError.truncated(offset: start + subheaderLength)
                }
                budget -= needed
                let exponent = flags.contains(.multiple) ? try reader.int8(at: start + 1) : fileExponent
                let x = try reader.floats(at: start + subheaderLength, count: points)
                let yStart = start + subheaderLength + points * 4
                let y = try yValues(reader, at: yStart, count: points, exponent: exponent, sixteenBit: flags.contains(.sixteenBit))
                curves.append((x, y.values))
                offset = yStart + y.byteCount
            }
        } else {
            guard declaredPoints > 0 else { throw GalacticSPCError.noData }
            let available = reader.count - newHeaderLength
            let xBytes = flags.contains(.sharedX) ? declaredPoints * 4 : 0
            let subfileBytes = subheaderLength + declaredPoints * minimumYBytes
            guard xBytes <= available else { throw GalacticSPCError.truncated(offset: newHeaderLength) }
            let fitting = (available - xBytes) / subfileBytes
            guard subfileCount <= fitting else {
                // Report where the first subfile that does not fit starts its data.
                throw GalacticSPCError.truncated(offset: newHeaderLength + xBytes + fitting * subfileBytes + subheaderLength)
            }
            var offset = newHeaderLength
            let x: [Double]
            if flags.contains(.sharedX) {
                x = try reader.floats(at: offset, count: declaredPoints)
                offset += declaredPoints * 4
            } else {
                x = linearlySpaced(from: first, to: last, count: declaredPoints)
            }
            for _ in 0..<subfileCount {
                let exponent = flags.contains(.multiple) ? try reader.int8(at: offset + 1) : fileExponent
                let y = try yValues(
                    reader, at: offset + subheaderLength, count: declaredPoints,
                    exponent: exponent, sixteenBit: flags.contains(.sixteenBit)
                )
                curves.append((x, y.values))
                offset += subheaderLength + y.byteCount
            }
        }

        metadata["subfile_count"] = "\(curves.count)"
        metadata["point_count"] = "\(curves.first?.x.count ?? 0)"
        return try makeFile(curves, name: name, xUnit: xUnit, yType: yType, yLabel: axisLabels.dropFirst().first, metadata: metadata)
    }

    // MARK: - Old format

    private static func readOld(_ reader: BinaryReader, name: String) throws -> GalacticSPCFile {
        guard reader.count >= oldHeaderLength else { throw GalacticSPCError.truncated(offset: reader.count) }
        let flags = Flags(rawValue: try reader.uint8(at: 0))
        // Old SPC stores fexp as a 16-bit integer: 0x0080 (+128) or -128 marks Float32 y.
        // Check raw Int16 before narrowing so 0x0080 does not clamp to Int8.max (127).
        let rawFileExponent = try reader.int16(at: 2)
        let fileExponent: Int8 = (rawFileExponent == 0x80 || rawFileExponent == -128)
            ? floatExponent
            : Int8(clamping: rawFileExponent)
        // The old header stores its point count as a Float32. Int(_:) traps on NaN,
        // infinity and out-of-range values, so convert only an exact whole number.
        let declared = try reader.float(at: 4)
        guard declared.isFinite, declared >= 0, let points = Int(exactly: declared) else {
            throw GalacticSPCError.invalidPointCount
        }
        let first = Double(try reader.float(at: 8))
        let last = Double(try reader.float(at: 12))
        let xType = try reader.uint8(at: 16)
        let yType = try reader.uint8(at: 17)
        guard points > 0 else { throw GalacticSPCError.noData }
        // Each subfile stores 4 bytes per point after the first subheader, which
        // ends the header; check that before building the x axis.
        guard points <= (reader.count - oldHeaderLength) / 4 else {
            throw GalacticSPCError.truncated(offset: oldHeaderLength)
        }

        var metadata: [String: String] = ["format_version": "old"]
        metadata["flags"] = String(format: "0x%02X", flags.rawValue)
        metadata["x_type"] = xTypeLabel(xType)
        metadata["y_type"] = yTypeLabel(yType)
        let dateAndZType = try reader.uint16(at: 18)
        let year = Int(dateAndZType & 0x0FFF)
        if year > 0 {
            metadata["date"] = String(
                format: "%04d-%02d-%02d %02d:%02d", year,
                Int(try reader.uint8(at: 20)), Int(try reader.uint8(at: 21)),
                Int(try reader.uint8(at: 22)), Int(try reader.uint8(at: 23))
            )
        }
        metadata["resolution"] = nonEmpty(try reader.string(at: 24, length: 8))
        metadata["comment"] = nonEmpty(try reader.string(at: 64, length: 130))
        // Old SPC also marks custom labels with ZTEXTL (15) in the year word's
        // upper nibble; retain TALABS support for files using the newer flag.
        let hasCustomLabels = flags.contains(.axisLabels) || dateAndZType >> 12 == 15
        let axisLabels = hasCustomLabels ? catalogLabels(try reader.slice(194, length: 30)) : []
        if axisLabels.contains(where: { !$0.isEmpty }) { metadata["axis_labels"] = axisLabels.joined(separator: " | ") }

        let xUnit = try xUnit(for: xType, label: axisLabels.first)
        let x = linearlySpaced(from: first, to: last, count: points)

        // The first subheader is the last 32 bytes of the header. Old files do not
        // count their subfiles; a multi-subfile file holds subheader + data blocks
        // until the bytes run out.
        var curves: [(x: [Double], y: [Double])] = []
        var offset = oldHeaderLength - subheaderLength
        repeat {
            let subExponent = try reader.int8(at: offset + 1)
            let exponent: Int8 = subExponent != 0 ? subExponent : fileExponent
            let dataStart = offset + subheaderLength
            let values: [Double]
            if exponent == floatExponent {
                values = try reader.floats(at: dataStart, count: points)
            } else {
                let raw = try reader.slice(dataStart, length: points * 4)
                let scale = pow(2, Double(Int(exponent) - 32))
                values = (0..<points).map { index in
                    let b = raw.startIndex + index * 4
                    let word = UInt32(raw[b + 1]) << 24 | UInt32(raw[b]) << 16 | UInt32(raw[b + 3]) << 8 | UInt32(raw[b + 2])
                    return Double(Int32(bitPattern: word)) * scale
                }
            }
            curves.append((x, values))
            offset = dataStart + points * 4
        } while flags.contains(.multiple) && reader.count - offset >= subheaderLength + points * 4

        metadata["subfile_count"] = "\(curves.count)"
        metadata["point_count"] = "\(points)"
        return try makeFile(curves, name: name, xUnit: xUnit, yType: yType, yLabel: axisLabels.dropFirst().first, metadata: metadata)
    }

    // MARK: - Shared

    private static func makeFile(
        _ curves: [(x: [Double], y: [Double])], name: String, xUnit: XUnit,
        yType: UInt8, yLabel: String?, metadata: [String: String]
    ) throws -> GalacticSPCFile {
        guard !curves.isEmpty else { throw GalacticSPCError.noData }
        var metadata = metadata
        let interpretation = yInterpretation(for: yType, label: yLabel)
        let yUnit = interpretation.unit
        var spectra: [Spectrum] = []
        for (index, curve) in curves.enumerated() {
            var y = curve.y
            if yUnit == .transmittancePercent {
                switch interpretation.scale {
                case .percent: break
                case .fraction:
                    y = y.map { $0 * 100 }
                    metadata["y_scaled_to_percent"] = "true"
                case .unspecified:
                    let scaled = transmittanceAsPercent(y)
                    y = scaled.values
                    if scaled.scaled { metadata["y_scaled_to_percent"] = "true" }
                }
            }
            do throws(SpectrumError) {
                spectra.append(try Spectrum(
                    name: curves.count > 1 ? "\(name) \(index + 1)" : name,
                    xValues: curve.x, yValues: y, xUnit: xUnit, yUnit: yUnit
                ))
            } catch {
                throw GalacticSPCError.invalidSpectrum(error)
            }
        }
        return GalacticSPCFile(spectra: spectra, metadata: metadata)
    }

    private static func yValues(
        _ reader: BinaryReader, at offset: Int, count: Int, exponent: Int8, sixteenBit: Bool
    ) throws(BinaryReader.OutOfBounds) -> (values: [Double], byteCount: Int) {
        if exponent == floatExponent {
            return (try reader.floats(at: offset, count: count), count * 4)
        }
        // Check the whole run before reserving room for it.
        _ = try reader.slice(offset, length: count * (sixteenBit ? 2 : 4))
        if sixteenBit {
            let scale = pow(2, Double(Int(exponent) - 16))
            var values: [Double] = []
            values.reserveCapacity(count)
            for index in 0..<count { values.append(Double(try reader.int16(at: offset + index * 2)) * scale) }
            return (values, count * 2)
        }
        let scale = pow(2, Double(Int(exponent) - 32))
        var values: [Double] = []
        values.reserveCapacity(count)
        for index in 0..<count { values.append(Double(try reader.int32(at: offset + index * 4)) * scale) }
        return (values, count * 4)
    }

    /// The log block: a 64-byte header (`logsizd` data size, `logtxto` offset of the
    /// text from the block start), then `key=value` lines.
    private static func logMetadata(_ reader: BinaryReader, at offset: Int) throws(BinaryReader.OutOfBounds) -> [String: String] {
        let size = Int(try reader.int32(at: offset))
        let textOffset = Int(try reader.int32(at: offset + 8))
        let start = offset + textOffset
        let length = max(0, min(size, reader.count - start))
        guard textOffset > 0, length > 0 else { return [:] }
        let raw = try reader.slice(start, length: length)
        let end = raw.firstIndex(of: 0) ?? raw.endIndex
        let text = String(raw[raw.startIndex..<end].map { Character(Unicode.Scalar($0)) })
        var metadata: [String: String] = [:]
        let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
        for line in lines {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty, !value.isEmpty { metadata["log." + key] = value }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { metadata["log_text"] = trimmed }
        return metadata
    }

    private static func catalogLabels(_ raw: ArraySlice<UInt8>) -> [String] {
        // SPC.H specifies positional X, Y, Z slots. Empty labels select that
        // axis's enum; removing empties would promote Y into the X slot.
        var labels = raw.split(separator: 0, omittingEmptySubsequences: false).prefix(3)
            .map { BinaryReader.decodeText($0) }
        while labels.count < 3 { labels.append("") }
        return labels
    }

    /// `fdate`: minute in bits 0–5, hour 6–10, day 11–15, month 16–19, year 20–31.
    private static func packedDate(_ value: UInt32) -> String? {
        guard value != 0 else { return nil }
        let year = Int(value >> 20), month = Int((value >> 16) & 0xF), day = Int((value >> 11) & 0x1F)
        let hour = Int((value >> 6) & 0x1F), minute = Int(value & 0x3F)
        guard year > 0 else { return nil }
        return String(format: "%04d-%02d-%02d %02d:%02d", year, month, day, hour, minute)
    }

    private static func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }

    static func xTypeLabel(_ type: UInt8) -> String {
        xTypes[Int(type)] ?? "type \(type)"
    }

    static func yTypeLabel(_ type: UInt8) -> String {
        yTypes[Int(type)] ?? "type \(type)"
    }

    // MARK: - Constants

    enum Version {
        static let new: UInt8 = 0x4B
        static let bigEndian: UInt8 = 0x4C
        static let old: UInt8 = 0x4D
    }

    struct Flags: OptionSet {
        let rawValue: UInt8
        static let sixteenBit = Flags(rawValue: 0x01)
        static let multiple = Flags(rawValue: 0x04)
        static let axisLabels = Flags(rawValue: 0x20)
        static let xyPerSubfile = Flags(rawValue: 0x40)
        static let sharedX = Flags(rawValue: 0x80)
    }

    private static let newHeaderLength = 512
    private static let oldHeaderLength = 256
    private static let subheaderLength = 32
    /// An exponent byte of 0x80 means the y values are `Float32`.
    private static let floatExponent = Int8(bitPattern: 0x80)

    private static let experimentTypes: [Int: String] = [
        0: "General", 1: "Gas chromatogram", 2: "General chromatogram", 3: "HPLC chromatogram",
        4: "FT-IR, FT-NIR, FT-Raman", 5: "NIR", 7: "UV-Vis", 8: "X-ray diffraction",
        9: "Mass spectrum", 10: "NMR", 11: "Raman", 12: "Fluorescence", 13: "Atomic",
        14: "Chromatography diode array",
    ]

    private static let xTypes: [Int: String] = [
        0: "Arbitrary", 1: "Wavenumber (cm-1)", 2: "Micrometers (um)", 3: "Nanometers (nm)",
        4: "Seconds", 5: "Minutes", 6: "Hertz (Hz)", 7: "Kilohertz (KHz)", 8: "Megahertz (MHz)",
        9: "Mass (M/z)", 10: "Parts per million (PPM)", 11: "Days", 12: "Years",
        13: "Raman Shift (cm-1)", 14: "eV", 15: "XYZ text labels", 16: "Diode Number",
        17: "Channel", 18: "Degrees", 19: "Temperature (F)", 20: "Temperature (C)",
        21: "Temperature (K)", 22: "Data Points", 23: "Milliseconds (mSec)",
        24: "Microseconds (uSec)", 25: "Nanoseconds (nSec)", 26: "Gigahertz (GHz)",
        27: "Centimeters (cm)", 28: "Meters (m)", 29: "Millimeters (mm)", 30: "Hours",
        255: "Double interferogram",
    ]

    private static let yTypes: [Int: String] = [
        0: "Arbitrary Intensity", 1: "Interferogram", 2: "Absorbance", 3: "Kubelka-Munk",
        4: "Counts", 5: "Volts", 6: "Degrees", 7: "Milliamps", 8: "Millimeters",
        9: "Millivolts", 10: "Log(1/R)", 11: "Percent", 12: "Intensity",
        13: "Relative Intensity", 14: "Energy", 16: "Decibel", 19: "Temperature (F)",
        20: "Temperature (C)", 21: "Temperature (K)", 22: "Index of Refraction [N]",
        23: "Extinction Coeff. [K]", 24: "Real", 25: "Imaginary", 26: "Complex",
        128: "Transmission", 129: "Reflectance", 130: "Arbitrary or Single Beam with Valley Peaks",
        131: "Emission",
    ]
}
