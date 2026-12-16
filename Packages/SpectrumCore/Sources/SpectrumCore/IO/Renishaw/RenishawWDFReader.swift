// Block layout read from renishawWiRE 0.1.16 (py-wdf-reader, https://github.com/alchem0x2A/py-wdf-reader),
// Copyright (c) 2022 T. Tian, MIT license (notice in NOTICE),
// whose unit and data-type constants credit the Gwyddion project's renishaw.c.
// No code was copied; this is a Swift reader written from that layout.

import Foundation

/// A decoded Renishaw WiRE `.wdf` file: one spectrum per acquisition (a single
/// scan has one; a series, depth profile or map has one per point), plus the
/// file's metadata as text.
public struct RenishawWDFFile: Sendable, Hashable {
    /// In acquisition order. For a map that is the order WiRE scanned the points.
    public let spectra: [Spectrum]
    /// Keys are listed on ``RenishawWDFReader``.
    public let metadata: [String: String]
}

public enum RenishawWDFError: Error, Equatable, Sendable {
    /// The file does not start with a `WDF1` header block.
    case notWDF
    /// A block or data array runs past the end of the file.
    case truncated(offset: Int)
    /// The file has no `DATA` or `XLST` block, or no complete spectrum.
    case noSpectrum
    /// The x list length and the points per spectrum disagree.
    case pointCountMismatch(points: Int, xValues: Int)
    /// The x list is in a unit ``XUnit`` does not cover (pixels, arbitrary, ...).
    case unsupportedXUnit(String)
    case invalidSpectrum(SpectrumError)
}

/// Decodes Renishaw WiRE `.wdf` Raman files: single scans, series (time or depth)
/// and maps.
///
/// The file is a chain of blocks, each starting with a 16-byte header: a 4-byte
/// ASCII name, a `UInt32` id and a `UInt64` size that includes the header. The
/// first block is `WDF1` (512 bytes):
/// - `0x3C` points per spectrum (`UInt32`), `0x40` capacity and `0x48` count of
///   spectra (`UInt64`; a measurement stopped early has count < capacity),
///   `0x50` accumulations, `0x54` y list length, `0x58` x list length, `0x5C`
///   number of origin lists (`UInt32`).
/// - `0x60` application name (24 bytes), `0x78` its version (four `UInt16`),
///   `0x80` scan type, `0x84` measurement type (`UInt32`: 1 single, 2 series, 3 map).
/// - `0x98` spectral (y) unit, `0x9C` laser wavenumber in cm⁻¹ (`Float32`).
/// - `0xD0` user name (32 bytes), `0xF0` title (to `0x200`).
///
/// `DATA` holds `count × points` `Float32` intensities after its block header.
/// `XLST` holds a data type and a unit (`UInt32` each) and then the x values
/// (`Float32`, x list length of them). `ORGN` holds per-spectrum origin lists
/// (stage X/Y/Z, time, ...); `WMAP` holds a map's grid size.
///
/// Units: x unit 1 (Raman shift) maps to ``XUnit/ramanShift`` (relative to the
/// laser line, not an absolute wavenumber), 2 and 3 to nanometres and 5 to
/// micrometres; others are refused. Code 2 is named
/// "Wavenumber" but renishawWiRE's `UnitType` and Gwyddion's renishaw.c both read
/// it as nm, so this reader does too. Intensities are
/// counts, so y is ``YUnit/arbitrary``.
///
/// Metadata keys (omitted when absent or empty): `title`, `user`, `application`,
/// `measurement_type`, `scan_type`, `laser_wavenumber` (cm⁻¹), `laser_wavelength_nm`,
/// `x_unit`, `y_unit`, `point_count`, `spectrum_count`, `capacity`,
/// `accumulation_count`, `incomplete` (`true` when count < capacity, or when the
/// file holds fewer whole spectra than the header's count),
/// `declared_spectrum_count` (the header's count, only when fewer were imported),
/// `map_width` / `map_height` (from `WMAP`), `origin_lists` (the ORGN labels and
/// units), `origin.<label>` (comma-separated per-spectrum values for spatial lists,
/// e.g. `origin.X`), and `blocks` (the block names in file order).
public enum RenishawWDFReader {
    public static let fileExtension = "wdf"

    public static func canRead(_ data: Data) -> Bool {
        data.count >= headerLength && data.prefix(4).elementsEqual(Array("WDF1".utf8))
    }

    /// - Parameter name: the spectra's display name, usually the file name without
    ///   its extension. With more than one spectrum, " 1", " 2", ... is appended.
    public static func read(_ data: Data, name: String) throws(RenishawWDFError) -> RenishawWDFFile {
        try read(bytes: [UInt8](data), name: name)
    }

    public static func read(bytes: [UInt8], name: String) throws(RenishawWDFError) -> RenishawWDFFile {
        guard bytes.count >= headerLength, bytes.prefix(4).elementsEqual(Array("WDF1".utf8)) else { throw .notWDF }
        let reader = BinaryReader(bytes: bytes)
        do {
            return try decode(reader, name: name)
        } catch let error as RenishawWDFError {
            throw error
        } catch let error as BinaryReader.OutOfBounds {
            throw .truncated(offset: error.offset)
        } catch {
            throw .notWDF
        }
    }

    struct Block {
        let name: String
        let offset: Int
        let size: Int
    }

    /// Walks the block chain. A block whose size would run past the end of the
    /// file ends the walk (the file was cut short), as does a zero-size block.
    static func blocks(_ reader: BinaryReader) throws -> [Block] {
        var blocks: [Block] = []
        var offset = 0
        while offset <= reader.count - blockHeaderLength {
            let name = String(decoding: try reader.slice(offset, length: 4), as: UTF8.self)
            let size = try reader.uint64(at: offset + 8)
            guard size >= UInt64(blockHeaderLength), size <= UInt64(reader.count - offset) else { break }
            blocks.append(Block(name: name, offset: offset, size: Int(size)))
            offset += Int(size)
        }
        return blocks
    }

    private static func decode(_ reader: BinaryReader, name: String) throws -> RenishawWDFFile {
        let blocks = try blocks(reader)
        guard let header = blocks.first, header.name == "WDF1", header.size == headerLength else {
            throw RenishawWDFError.notWDF
        }
        let points = Int(try reader.uint32(at: 0x3C))
        let capacity = try reader.uint64(at: 0x40)
        let count = try reader.uint64(at: 0x48)
        let xLength = Int(try reader.uint32(at: 0x58))
        let originCount = Int(try reader.uint32(at: 0x5C))

        var metadata: [String: String] = [:]
        metadata["title"] = nonEmpty(try reader.string(at: 0xF0, length: headerLength - 0xF0))
        metadata["user"] = nonEmpty(try reader.string(at: 0xD0, length: 0xF0 - 0xD0))
        let application = try reader.string(at: 0x60, length: 24)
        if !application.isEmpty {
            let version = try (0..<4).map { "\(try reader.uint16(at: 0x78 + $0 * 2))" }.joined(separator: ".")
            metadata["application"] = "\(application) \(version)"
        }
        metadata["measurement_type"] = measurementTypes[try reader.uint32(at: 0x84)]
        metadata["scan_type"] = scanTypes[try reader.uint32(at: 0x80)]
        metadata["y_unit"] = unitLabel(try reader.uint32(at: 0x98))
        let laser = Double(try reader.float(at: 0x9C))
        if laser.isFinite, laser > 0 {
            metadata["laser_wavenumber"] = format(laser)
            metadata["laser_wavelength_nm"] = format(1e7 / laser)
        }
        metadata["accumulation_count"] = "\(try reader.uint32(at: 0x50))"
        metadata["capacity"] = "\(capacity)"
        // A measurement stopped early (count < capacity) holds every spectrum it
        // recorded but not every one it was set up for. A damaged file is flagged below.
        if count < capacity { metadata["incomplete"] = "true" }
        metadata["blocks"] = blocks.map { $0.name.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")

        guard let data = blocks.first(where: { $0.name == "DATA" }),
              let xList = blocks.first(where: { $0.name == "XLST" }),
              points > 0, count > 0 else { throw RenishawWDFError.noSpectrum }
        guard xLength == points else { throw RenishawWDFError.pointCountMismatch(points: points, xValues: xLength) }
        guard xList.size >= 24 + points * 4 else { throw RenishawWDFError.truncated(offset: xList.offset + 24) }

        let xUnitCode = try reader.uint32(at: xList.offset + 20)
        metadata["x_unit"] = unitLabel(xUnitCode)
        guard let xUnit = xUnits[xUnitCode] else { throw RenishawWDFError.unsupportedXUnit(unitLabel(xUnitCode)) }
        let x = try reader.floats(at: xList.offset + 24, count: points)

        // Only whole spectra that are actually stored are read: a block cut short
        // (a partial last spectrum), or a header claiming more spectra than the block
        // holds, keeps what fits. That salvage is never silent: the result is marked
        // incomplete and the declared count is kept next to the imported one.
        let stored = (data.size - blockHeaderLength) / (points * 4)
        let spectrumCount = Int(min(count, UInt64(stored)))
        guard spectrumCount > 0 else { throw RenishawWDFError.noSpectrum }
        metadata["point_count"] = "\(points)"
        metadata["spectrum_count"] = "\(spectrumCount)"
        if UInt64(spectrumCount) < count {
            metadata["incomplete"] = "true"
            metadata["declared_spectrum_count"] = "\(count)"
        }

        if let map = blocks.first(where: { $0.name == "WMAP" }), map.size >= 0x38 {
            metadata["map_width"] = "\(try reader.uint32(at: map.offset + 0x30))"
            metadata["map_height"] = "\(try reader.uint32(at: map.offset + 0x34))"
        }
        if let origin = blocks.first(where: { $0.name == "ORGN" }), originCount > 0, capacity <= UInt64(origin.size) {
            metadata.merge(try originMetadata(reader, block: origin, lists: originCount,
                                              capacity: Int(capacity), count: min(spectrumCount, Int(capacity)))) { current, _ in current }
        }

        var spectra: [Spectrum] = []
        spectra.reserveCapacity(spectrumCount)
        for index in 0..<spectrumCount {
            let y = try reader.floats(at: data.offset + blockHeaderLength + index * points * 4, count: points)
            do throws(SpectrumError) {
                spectra.append(try Spectrum(
                    name: spectrumCount > 1 ? "\(name) \(index + 1)" : name,
                    xValues: x, yValues: y, xUnit: xUnit, yUnit: .arbitrary
                ))
            } catch {
                throw RenishawWDFError.invalidSpectrum(error)
            }
        }
        return RenishawWDFFile(spectra: spectra, metadata: metadata)
    }

    /// `ORGN`: a `UInt32` list count at +0x10, then from +0x14 one entry per list:
    /// a `UInt32` data type (top bit flags the list as a primary axis), a `UInt32`
    /// unit, a 16-byte label and `capacity` 8-byte values (`Float64`; `Int64`
    /// ticks of 100 ns for time). Spatial lists (X, Y, Z) are kept per spectrum.
    private static func originMetadata(
        _ reader: BinaryReader, block: Block, lists: Int, capacity: Int, count: Int
    ) throws -> [String: String] {
        var metadata: [String: String] = [:]
        var descriptions: [String] = []
        var offset = block.offset + 0x14
        let stride = 0x18 + 8 * capacity
        for _ in 0..<lists {
            guard offset + stride <= block.offset + block.size else { break }
            let type = try reader.uint32(at: offset) & 0x7FFF_FFFF
            let unit = try reader.uint32(at: offset + 4)
            let label = try reader.string(at: offset + 8, length: 16)
            let unitText = unitLabel(unit)
            descriptions.append(unitText.isEmpty ? label : "\(label) (\(unitText))")
            if spatialTypes.contains(type), !label.isEmpty {
                let values = try (0..<count).map { format(try reader.double(at: offset + 0x18 + $0 * 8)) }
                metadata["origin.\(label)"] = values.joined(separator: ",")
            }
            offset += stride
        }
        if !descriptions.isEmpty { metadata["origin_lists"] = descriptions.joined(separator: ", ") }
        return metadata
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.6g", value)
    }

    private static func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }

    static func unitLabel(_ code: UInt32) -> String {
        units[code] ?? "unit \(code)"
    }

    // MARK: - Constants

    private static let headerLength = 512
    private static let blockHeaderLength = 16

    private static let xUnits: [UInt32: XUnit] = [
        1: .ramanShift, 2: .wavelengthNanometers, 3: .wavelengthNanometers, 4: .electronVolts, 5: .wavelengthMicrometers,
    ]

    /// Spatial X, Y, Z data types in `ORGN`.
    private static let spatialTypes: Set<UInt32> = [3, 4, 5]

    private static let units: [UInt32: String] = [
        0: "Arbitrary", 1: "Raman shift (cm-1)", 2: "Wavenumber (nm)", 3: "Nanometres",
        4: "Electron volts", 5: "Micrometres", 6: "Counts", 7: "Electrons", 8: "Millimetres",
        9: "Metres", 10: "Kelvin", 11: "Pascal", 12: "Seconds", 13: "Milliseconds", 14: "Hours",
        15: "Days", 16: "Pixels", 17: "Intensity", 18: "Relative intensity", 19: "Degrees",
        20: "Radians", 21: "Celsius", 22: "Fahrenheit", 23: "Kelvin per minute", 24: "File time",
        25: "Microseconds",
    ]

    private static let measurementTypes: [UInt32: String] = [
        0: "Unspecified", 1: "Single", 2: "Series", 3: "Map",
    ]

    private static let scanTypes: [UInt32: String] = [
        0: "Unspecified", 1: "Static", 2: "Continuous", 3: "Step repeat", 4: "Filter scan",
        5: "Filter image", 6: "StreamLine", 7: "StreamLineHR", 8: "Point detector",
    ]
}
