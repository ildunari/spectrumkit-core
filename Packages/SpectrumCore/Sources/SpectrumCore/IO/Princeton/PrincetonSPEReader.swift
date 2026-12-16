// Layout from Princeton Instruments' published SPE file specifications (WinSpec/WinView
// "WINHEAD.TXT" for 2.x headers, the "SPE 3.0 File Format Specification" for the XML
// footer), cross-checked against imageio 2.38.1's SPE plugin (BSD-2-Clause) and spe2py
// 2.0.0's spe_loader (MIT). No code was copied.

import Foundation

/// A decoded Princeton Instruments / Roper Scientific `.spe` file: one spectrum per
/// frame, region and row, plus the file's metadata as text.
public struct PrincetonSPEFile: Sendable, Hashable {
    /// Frame by frame; within a frame, region by region and row by row.
    public let spectra: [Spectrum]
    /// Keys are listed on ``PrincetonSPEReader``.
    public let metadata: [String: String]
}

public enum PrincetonSPEError: Error, Equatable, Sendable {
    /// The 4100-byte header is missing or does not end in the 0x5555 marker.
    case notSPE
    /// The data or the XML footer runs past the end of the file.
    case truncated(offset: Int)
    /// The pixel data type code is not one SPE defines (0, 1, 2, 3, 5, 6, 8).
    case unsupportedDataType(Int)
    /// The header or footer gives no frame size, or the file holds no frame.
    case noData
    /// The file has no wavelength calibration, so x would only be pixel numbers;
    /// this reader requires a calibrated axis.
    case uncalibrated
    /// An SPE 3.0 footer that cannot be read (no `DataFormat` block).
    case invalidFooter
    /// An SPE 3.0 wavelength list with an empty or non-numeric entry (the entry,
    /// empty when it is blank), so its wavelengths cannot be matched to columns.
    case invalidWavelengths(String)
    /// A 2.x calibration polynomial in a unit code other than 4 (nm) or 6 (relative cm⁻¹).
    case unsupportedCalibrationUnit(Int)
    /// A 3.0 wavelength mapping rotated relative to the sensor (mapping → sensor
    /// orientation), so its wavelengths do not lie along the spectra.
    case unsupportedOrientation(String)
    /// A 2.x file whose regions of interest cover different columns.
    case unsupportedRegions
    case invalidSpectrum(SpectrumError)
}

/// Decodes Princeton Instruments `.spe` files from WinSpec/WinView (header versions
/// 1.x–2.x) and LightField (SPE 3.0, with an XML footer).
///
/// Every version starts with the same 4100-byte little-endian header ending in
/// `0x5555` at byte 4098, and stores pixel data from byte 4100:
/// - Byte 42 x size (`UInt16`), 656 y size, 1446 frame count (`Int32`), 108 data type
///   (`Int16`: 0 `Float32`, 1 `Int32`, 2 `Int16`, 3 `UInt16`, 5 `Float64`, 6 `UInt8`,
///   8 `UInt32`), 1992 header version (`Float32`), 678 XML footer offset (`UInt64`).
/// - 2.x x calibration at byte 3000: `current_unit` (the unit WinSpec displayed) at
///   3016, `calib_valid` at 3098, `polynom_unit` (the unit the polynomial gives) at
///   3100, `polynom_order` at 3101 and up to six `Float64` `polynom_coeff` at 3263,
///   applied to 1-based pixel numbers. `laser_position` at 3311 is the Raman
///   excitation in nm. A `calib_valid` of 0 means there is no calibration. WINHEAD.TXT
///   does not list the unit codes; the reader accepts the two it can check against a
///   WinSpec export of the sample file: 4 (nm) and 6 (relative cm⁻¹, Raman shift).
///   A polynomial in nm displayed as Raman shift with a laser line set is converted,
///   10⁷/λ_laser − 10⁷/λ (cm⁻¹), as WinSpec shows and exports it; a polynomial in
///   relative cm⁻¹ is used as is; both give ``XUnit/ramanShift``. Any other
///   polynomial unit is refused with
///   ``PrincetonSPEError/unsupportedCalibrationUnit(_:)``. The axis label at 3018 is
///   kept as metadata only.
/// - 3.0: the footer's `DataFormat` lists a frame's regions (width, height, byte
///   stride). The frame's `calibrations` ids name the `WavelengthMapping` that
///   applies; its `Wavelength` lists one wavelength (nm) per sensor column. The list
///   is in the mapping's `orientation` and is reversed when the region's
///   `SensorInformation` orientation runs the columns the other way. A region's
///   `SensorMapping` (x offset, binning) picks its columns; a binned column takes
///   the mean of the wavelengths it covers. Bytes between a frame's regions and its
///   stride (per-frame metadata) are skipped. Frames must end before the footer
///   offset.
/// - 2.x regions of interest over the same columns give more rows; over different
///   columns the file is refused with ``PrincetonSPEError/unsupportedRegions``.
///
/// Files without a calibration are refused with ``PrincetonSPEError/uncalibrated``.
/// Intensities are counts, so y is ``YUnit/arbitrary``.
///
/// Metadata keys (omitted when absent): `header_version`, `data_type`,
/// `frame_count`, `region_count`, `point_count`, `spectrum_count`, `x_axis`
/// (`wavelength` or `raman_shift`), and for 2.x `date`, `exposure_s`,
/// `detector_temperature_c`, `comments`, `calibration_label`,
/// `calibration_coefficients`, `calibration_unit_codes` (current, input and
/// polynomial unit bytes, as stored), `laser_wavelength_nm`, `center_wavelength_nm`;
/// for 3.0 `software`, `created`, `camera`, `spectrometer`, `grating`,
/// `center_wavelength_nm`, `exposure_ms`, `laser_wavelength_nm` (when LightField
/// marks it relevant) and `wavelength_mapping_orientation`.
public enum PrincetonSPEReader {
    public static let fileExtension = "spe"

    /// True when the header is long enough, ends in the 0x5555 marker and gives a
    /// plausible header version (1 to 10). Other programs (XPS, gamma spectrometry)
    /// also use `.spe`; they lack the marker.
    public static func canRead(_ data: Data) -> Bool {
        guard data.count >= dataStart else { return false }
        let start = data.startIndex
        guard data[start + 4098] == 0x55, data[start + 4099] == 0x55 else { return false }
        let bits = (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[start + 1992 + $1]) << (8 * $1) }
        let version = Float(bitPattern: bits)
        return version >= 1 && version < 10
    }

    /// - Parameter name: the spectra's display name, usually the file name without
    ///   its extension. With more than one spectrum, " 1", " 2", ... is appended.
    public static func read(_ data: Data, name: String) throws(PrincetonSPEError) -> PrincetonSPEFile {
        try read(bytes: [UInt8](data), name: name)
    }

    public static func read(bytes: [UInt8], name: String) throws(PrincetonSPEError) -> PrincetonSPEFile {
        guard bytes.count >= dataStart, bytes[4098] == 0x55, bytes[4099] == 0x55 else { throw .notSPE }
        let reader = BinaryReader(bytes: bytes)
        do {
            let version = Double(try reader.float(at: 1992))
            let footerOffset = try reader.uint64(at: 678)
            if version >= 3, footerOffset > 0 {
                return try readVersion3(reader, name: name, version: version, footerOffset: footerOffset)
            }
            return try readVersion2(reader, name: name, version: version)
        } catch let error as PrincetonSPEError {
            throw error
        } catch let error as BinaryReader.OutOfBounds {
            throw .truncated(offset: error.offset)
        } catch {
            throw .notSPE
        }
    }

    /// One block of pixels inside a frame: `columns × rows` values starting at
    /// `offset` bytes into the frame, with an x value per column.
    struct Region {
        let offset: Int
        let columns: Int
        let rows: Int
        let x: [Double]
    }

    // MARK: - 1.x / 2.x

    private static func readVersion2(_ reader: BinaryReader, name: String, version: Double) throws -> PrincetonSPEFile {
        let columns = Int(try reader.uint16(at: 42))
        let rows = Int(try reader.uint16(at: 656))
        let frames = Int(try reader.int32(at: 1446))
        let type = try dataType(Int(try reader.int16(at: 108)))
        guard columns > 0, rows > 0, frames > 0 else { throw PrincetonSPEError.noData }
        // Several regions of interest (NumROI at 1510, ROIinfo at 1512: start x, end
        // x, x group, start y, end y, y group) are stored one after another. Over the
        // same columns they are just more rows; over different columns each would
        // need its own x axis, and the header does not say how the calibration's
        // pixel numbers relate to them, so those files are refused.
        let roiCount = min(Int(try reader.int16(at: 1510)), 10)
        if roiCount > 1 {
            let spans = try (0..<roiCount).map { index in
                try (0..<3).map { try reader.uint16(at: 1512 + index * 12 + $0 * 2) }
            }
            guard spans.allSatisfy({ $0 == spans[0] }) else { throw PrincetonSPEError.unsupportedRegions }
        }

        var metadata = commonMetadata(version: version, type: type)
        metadata["date"] = nonEmpty(try reader.string(at: 20, length: 10))
        let exposure = Double(try reader.float(at: 10))
        if exposure.isFinite, exposure > 0 { metadata["exposure_s"] = format(exposure) }
        let temperature = Double(try reader.float(at: 36))
        if temperature.isFinite, temperature != 0 { metadata["detector_temperature_c"] = format(temperature) }
        let comments = try (0..<5).map { try reader.string(at: 200 + $0 * 80, length: 80) }.filter { !$0.isEmpty }
        if !comments.isEmpty { metadata["comments"] = comments.joined(separator: "\n") }
        let center = Double(try reader.float(at: 72))
        if center.isFinite, center > 0 { metadata["center_wavelength_nm"] = format(center) }

        // X calibration (WINHEAD.TXT `CALIBRATION xcalibration` at 3000).
        let label = try reader.string(at: 3018, length: 40)
        metadata["calibration_label"] = nonEmpty(label)
        let order = Int(try reader.uint8(at: 3101))
        let laser = try reader.double(at: 3311)
        let currentUnit = Int(try reader.uint8(at: 3016)), polynomUnit = Int(try reader.uint8(at: 3100))
        metadata["calibration_unit_codes"] = "\(currentUnit) \(try reader.uint8(at: 3099)) \(polynomUnit)"
        guard try reader.uint8(at: 3098) != 0, (1...5).contains(order) else { throw PrincetonSPEError.uncalibrated }
        let coefficients = try (0...order).map { try reader.double(at: 3263 + $0 * 8) }
        guard coefficients.allSatisfy(\.isFinite), coefficients.dropFirst().contains(where: { $0 != 0 }) else {
            throw PrincetonSPEError.uncalibrated
        }
        metadata["calibration_coefficients"] = coefficients.map { "\($0)" }.joined(separator: " ")
        var x = (1...columns).map { pixel in
            coefficients.reversed().reduce(0) { $0 * Double(pixel) + $1 }
        }
        let hasLaser = laser.isFinite && laser > 0
        if hasLaser {
            metadata["laser_wavelength_nm"] = format(laser)
        }
        switch polynomUnit {
        case Self.unitNanometres where currentUnit == Self.unitRelativeWavenumber && hasLaser:
            x = x.map { 1e7 / laser - 1e7 / $0 }
            metadata["x_axis"] = "raman_shift"
        case Self.unitNanometres:
            metadata["x_axis"] = "wavelength"
        case Self.unitRelativeWavenumber:
            metadata["x_axis"] = "raman_shift"
        default:
            throw PrincetonSPEError.unsupportedCalibrationUnit(polynomUnit)
        }
        let xUnit: XUnit = metadata["x_axis"] == "raman_shift" ? .ramanShift : .wavelengthNanometers
        let frameBytes = columns * rows * type.size
        let region = Region(offset: 0, columns: columns, rows: rows, x: x)
        return try makeFile(reader, name: name, frames: frames, frameStride: frameBytes, dataEnd: reader.count,
                            regions: [region], type: type, xUnit: xUnit, metadata: metadata)
    }

    // MARK: - 3.0

    private static func readVersion3(
        _ reader: BinaryReader, name: String, version: Double, footerOffset: UInt64
    ) throws -> PrincetonSPEFile {
        guard footerOffset >= UInt64(dataStart), footerOffset < UInt64(reader.count) else {
            throw PrincetonSPEError.truncated(offset: Int(clamping: footerOffset))
        }
        let footerBytes = try reader.slice(Int(footerOffset), length: reader.count - Int(footerOffset))
        let footer = SPEXMLFooter(text: String(decoding: footerBytes, as: UTF8.self))

        let blocks = footer.elements(named: "DataBlock")
        guard let frame = blocks.first(where: { $0.attributes["type"] == "Frame" }) else {
            throw PrincetonSPEError.invalidFooter
        }
        let regionBlocks = blocks.filter { $0.attributes["type"] == "Region" }
        guard !regionBlocks.isEmpty else { throw PrincetonSPEError.invalidFooter }
        let headerType = Int(try reader.int16(at: 108))
        let type: DataType
        if let named = dataType(pixelFormat: frame.attributes["pixelFormat"]) {
            type = named
        } else {
            type = try dataType(headerType)
        }
        let headerFrames = Int(try reader.int32(at: 1446))
        let frames = Int(frame.attributes["count"] ?? "") ?? headerFrames
        guard frames > 0 else { throw PrincetonSPEError.noData }

        var metadata = commonMetadata(version: version, type: type)
        metadata.merge(footerMetadata(footer)) { current, _ in current }

        // Wavelengths, one per sensor column, from the WavelengthMapping the frame's
        // calibrations ids name (a footer can keep other mappings). Without ids, the
        // first mapping. Older LightField versions write `WavelengthError`
        // (wavelength,error pairs) instead of `Wavelength`.
        let frameIDs = Set((frame.attributes["calibrations"] ?? "").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        })
        let mappingElements = footer.elements(named: "WavelengthMapping")
        let mapping = frameIDs.isEmpty
            ? mappingElements.first
            : mappingElements.first { frameIDs.contains($0.attributes["id"] ?? "") }
        metadata["wavelength_mapping_orientation"] = mapping?.attributes["orientation"]
        let mappingText = SPEXMLFooter(text: mapping?.content ?? "")
        var wavelengths = try wavelengthList(mappingText.first("Wavelength")?.content, pairs: false)
        if wavelengths.isEmpty, let pairs = mappingText.first("WavelengthError")?.content {
            // Pairs are comma-delimited; within a pair, wavelength and error are
            // separated by whitespace (SPE 3.0 specification, chapter 4).
            wavelengths = try wavelengthList(pairs, pairs: true)
        }
        guard !wavelengths.isEmpty, wavelengths.allSatisfy(\.isFinite) else { throw PrincetonSPEError.uncalibrated }

        // A region's calibrations attribute names its SensorInformation and
        // SensorMapping by id.
        var mappings: [String: SPEXMLFooter.Element] = [:]
        for element in footer.elements(named: "SensorMapping") {
            if let id = element.attributes["id"] { mappings[id] = element }
        }
        let sensorInformation = footer.elements(named: "SensorInformation")
        var regions: [Region] = []
        var offset = 0
        for block in regionBlocks {
            guard let columns = Int(block.attributes["width"] ?? ""), let rows = Int(block.attributes["height"] ?? ""),
                  columns > 0, rows > 0, columns <= reader.count, rows <= reader.count / columns else {
                throw PrincetonSPEError.invalidFooter
            }
            let ids = (block.attributes["calibrations"] ?? "").split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            let sensor = ids.compactMap { mappings[$0] }.first
            let start = Int(sensor?.attributes["x"] ?? "") ?? 0
            let binning = max(1, Int(sensor?.attributes["xBinning"] ?? "") ?? 1)
            // The wavelength list is in the mapping's orientation; the pixels and the
            // SensorMapping are in the sensor's (SensorInformation) orientation.
            let information = sensorInformation.first { ids.contains($0.attributes["id"] ?? "") } ?? sensorInformation.first
            let mappingOrientation = mapping?.attributes["orientation"]
            let sensorOrientation = information?.attributes["orientation"] ?? mappingOrientation
            guard let reversed = columnsReversed(mapping: mappingOrientation, sensor: sensorOrientation) else {
                throw PrincetonSPEError.unsupportedOrientation(
                    "\(mappingOrientation ?? "Normal") → \(sensorOrientation ?? "Normal")"
                )
            }
            let wavelengths = reversed ? Array(wavelengths.reversed()) : wavelengths
            let x: [Double]
            if sensor == nil, wavelengths.count == columns {
                x = wavelengths
            } else {
                // Division first, so a huge binning cannot overflow.
                guard start >= 0, start <= wavelengths.count,
                      binning <= (wavelengths.count - start) / columns else {
                    throw PrincetonSPEError.uncalibrated
                }
                x = (0..<columns).map { column in
                    let first = start + column * binning
                    return wavelengths[first..<(first + binning)].reduce(0, +) / Double(binning)
                }
            }
            regions.append(Region(offset: offset, columns: columns, rows: rows, x: x))
            let stride = Int(block.attributes["stride"] ?? "") ?? columns * rows * type.size
            // No region can be larger than the file; checking that keeps the sum small.
            guard stride <= reader.count else { throw PrincetonSPEError.truncated(offset: reader.count) }
            offset += max(stride, columns * rows * type.size)
            guard offset <= reader.count else { throw PrincetonSPEError.truncated(offset: reader.count) }
        }
        let frameStride = max(Int(frame.attributes["stride"] ?? "") ?? offset, offset)
        metadata["region_count"] = "\(regions.count)"
        metadata["x_axis"] = "wavelength"
        return try makeFile(reader, name: name, frames: frames, frameStride: frameStride, dataEnd: Int(footerOffset),
                            regions: regions, type: type, xUnit: .wavelengthNanometers, metadata: metadata)
    }

    /// Whether a wavelength list given in the `mapping` orientation runs the other way
    /// along the columns of a sensor in the `sensor` orientation (SPE 3.0
    /// orientations: `Normal`, or a comma list of `FlippedHorizontally`,
    /// `FlippedVertically` and `RotatedClockwise`, rotation applied after the flips).
    /// Unrotated, columns run along the Normal x axis, so a horizontal flip reverses
    /// them; rotated, they run along the Normal y axis, so a vertical flip does. Nil
    /// when only one of the two is rotated: the wavelengths then lie along the rows.
    static func columnsReversed(mapping: String?, sensor: String?) -> Bool? {
        func parts(_ text: String?) -> Set<String> {
            Set((text ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        }
        let from = parts(mapping), to = parts(sensor)
        let rotated = from.contains("RotatedClockwise")
        guard rotated == to.contains("RotatedClockwise") else { return nil }
        let flip = rotated ? "FlippedVertically" : "FlippedHorizontally"
        return from.contains(flip) != to.contains(flip)
    }

    private static func footerMetadata(_ footer: SPEXMLFooter) -> [String: String] {
        var metadata: [String: String] = [:]
        if let origin = footer.first("Origin") {
            let software = [origin.attributes["software"], origin.attributes["softwareVersion"]].compactMap { $0 }
            if !software.isEmpty { metadata["software"] = software.joined(separator: " ") }
            metadata["created"] = origin.attributes["created"]
        }
        metadata["camera"] = footer.elements(named: "Camera").lazy.compactMap { $0.attributes["model"] }.first
        metadata["spectrometer"] = footer.elements(named: "Spectrometer").lazy.compactMap { $0.attributes["model"] }.first
        if let grating = footer.elements(named: "Grating").first(where: { $0.content?.contains("<Selected") == true }),
           let selected = SPEXMLFooter(text: grating.content ?? "").value("Selected") {
            metadata["grating"] = selected
        }
        metadata["center_wavelength_nm"] = footer.value("CenterWavelength")
        metadata["exposure_ms"] = footer.value("ExposureTime")
        if let laser = footer.first("WavelengthLaserLine"), laser.attributes["relevance"] != "False",
           let value = footer.value("WavelengthLaserLine") {
            metadata["laser_wavelength_nm"] = value
        }
        return metadata
    }

    // MARK: - Shared

    private static func makeFile(
        _ reader: BinaryReader, name: String, frames: Int, frameStride: Int, dataEnd: Int, regions: [Region],
        type: DataType, xUnit: XUnit, metadata: [String: String]
    ) throws -> PrincetonSPEFile {
        var metadata = metadata
        guard frameStride > 0 else { throw PrincetonSPEError.noData }
        // Check the frames fit before building anything, so a header claiming
        // millions of frames is refused as truncated. `dataEnd` is the XML footer's
        // offset for 3.0, so footer text is never read as pixels.
        let available = dataEnd - dataStart
        guard frames <= available / frameStride else {
            throw PrincetonSPEError.truncated(offset: dataEnd)
        }
        let count = frames * regions.reduce(0) { $0 + $1.rows }
        metadata["frame_count"] = "\(frames)"
        metadata["point_count"] = "\(regions.map(\.columns).max() ?? 0)"
        metadata["spectrum_count"] = "\(count)"

        var spectra: [Spectrum] = []
        spectra.reserveCapacity(count)
        for frame in 0..<frames {
            for region in regions {
                for row in 0..<region.rows {
                    let start = dataStart + frame * frameStride + region.offset + row * region.columns * type.size
                    let y = try values(reader, at: start, count: region.columns, type: type)
                    let label = count > 1 ? "\(name) \(spectra.count + 1)" : name
                    do throws(SpectrumError) {
                        spectra.append(try Spectrum(name: label, xValues: region.x, yValues: y, xUnit: xUnit, yUnit: .arbitrary))
                    } catch {
                        throw PrincetonSPEError.invalidSpectrum(error)
                    }
                }
            }
        }
        guard !spectra.isEmpty else { throw PrincetonSPEError.noData }
        return PrincetonSPEFile(spectra: spectra, metadata: metadata)
    }

    private static func values(_ reader: BinaryReader, at offset: Int, count: Int, type: DataType) throws -> [Double] {
        if type == .float32 { return try reader.floats(at: offset, count: count) }
        _ = try reader.slice(offset, length: count * type.size)
        return try (0..<count).map { index in
            let at = offset + index * type.size
            switch type {
            case .float32: return Double(try reader.float(at: at))
            case .float64: return try reader.double(at: at)
            case .int32: return Double(try reader.int32(at: at))
            case .int16: return Double(try reader.int16(at: at))
            case .uint16: return Double(try reader.uint16(at: at))
            case .uint32: return Double(try reader.uint32(at: at))
            case .uint8: return Double(try reader.uint8(at: at))
            }
        }
    }

    private static func commonMetadata(version: Double, type: DataType) -> [String: String] {
        ["header_version": format(version), "data_type": type.label]
    }

    /// A footer wavelength list: comma- (or whitespace-) separated wavelengths, or
    /// with `pairs`, comma-separated "wavelength error" pairs, of which the first
    /// value is kept. A trailing comma is allowed; an empty or non-numeric entry
    /// is refused, since dropping it would shift every later column's wavelength.
    private static func wavelengthList(_ text: String?, pairs: Bool) throws(PrincetonSPEError) -> [Double] {
        var wavelengths: [Double] = []
        for entry in DelimitedNumbers.entries(text ?? "", separator: ",") {
            guard let values = DelimitedNumbers.values(entry) else { throw .invalidWavelengths(entry) }
            if pairs { wavelengths.append(values[0]) } else { wavelengths += values }
        }
        return wavelengths
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.6g", value)
    }

    private static func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }

    enum DataType: Equatable {
        case float32, int32, int16, uint16, float64, uint8, uint32

        var size: Int {
            switch self {
            case .float32, .int32, .uint32: 4
            case .int16, .uint16: 2
            case .float64: 8
            case .uint8: 1
            }
        }

        var label: String {
            switch self {
            case .float32: "float32"
            case .int32: "int32"
            case .int16: "int16"
            case .uint16: "uint16"
            case .float64: "float64"
            case .uint8: "uint8"
            case .uint32: "uint32"
            }
        }
    }

    private static func dataType(_ code: Int) throws(PrincetonSPEError) -> DataType {
        switch code {
        case 0: .float32
        case 1: .int32
        case 2: .int16
        case 3: .uint16
        case 5: .float64
        case 6: .uint8
        case 8: .uint32
        default: throw .unsupportedDataType(code)
        }
    }

    /// LightField's `pixelFormat` names; nil for a name this reader does not know,
    /// so the header's type code decides.
    private static func dataType(pixelFormat: String?) -> DataType? {
        switch pixelFormat {
        case "MonochromeFloating32": .float32
        case "MonochromeFloating64": .float64
        case "MonochromeUnsigned16": .uint16
        case "MonochromeUnsigned32": .uint32
        case "MonochromeSigned16": .int16
        case "MonochromeSigned32": .int32
        case "MonochromeUnsigned8": .uint8
        default: nil
        }
    }

    private static let dataStart = 4100

    /// WinSpec calibration unit codes, as stored in the sample file whose WinSpec
    /// export shows a nanometre polynomial displayed as relative cm⁻¹.
    private static let unitNanometres = 4
    private static let unitRelativeWavenumber = 6
}
