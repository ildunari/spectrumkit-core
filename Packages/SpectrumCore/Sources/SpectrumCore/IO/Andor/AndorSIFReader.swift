// Layout read from sif_parser 0.3.6 (https://github.com/fujiisoup/sif_parser), BSD-3-Clause,
// itself based on Marcel Leutenegger's MATLAB sifread (BSD); notices in NOTICE.
// No code was copied; this reader finds the image block by its structure instead of
// sif_parser's per-version line counts.

import Foundation

/// A decoded Andor Solis `.sif` file: one spectrum per frame, sub-image and row,
/// plus the file's metadata as text.
public struct AndorSIFFile: Sendable, Hashable {
    /// Frame by frame (a kinetic series has several); within a frame, sub-image by
    /// sub-image and row by row. A full-vertical-binning spectrum has one row.
    public let spectra: [Spectrum]
    /// Keys are listed on ``AndorSIFReader``.
    public let metadata: [String: String]
}

public enum AndorSIFError: Error, Equatable, Sendable {
    /// The file does not start with "Andor Technology Multi-Channel File".
    case notSIF
    /// The header ends early or the pixel data runs past the end of the file.
    case truncated(offset: Int)
    /// The image description (axis names and frame layout) was not found; the file
    /// may be from a SIF version this reader has not seen.
    case unrecognizedLayout
    /// The file has no wavelength calibration (x is only pixel numbers); this reader
    /// requires a calibrated axis.
    case uncalibrated
    /// A per-frame calibration line (given) with an empty or non-numeric coefficient.
    case invalidCalibration(String)
    /// The x axis is calibrated in a unit ``XUnit`` does not cover.
    case unsupportedXUnit(String)
    case invalidSpectrum(SpectrumError)
}

/// Decodes Andor Technology Solis `.sif` spectra (iDus, Newton and other cameras
/// on Shamrock/Kymera spectrographs).
///
/// A SIF file is text lines with binary fields between them, then `Float32` pixels.
/// The parts this reader uses:
/// - Line 1 is the signature. Line 3 starts with the SIF version, the acquisition
///   time (Unix seconds, 5th value) and the detector temperature (6th); after ten
///   bytes of flags come exposure time, cycle time, accumulated cycle time and the
///   number of accumulations. Line 4 names the detector; line 5 holds its size and
///   the length of the original file name, which follows. Then a length-prefixed
///   user text, which can hold "Calibration data for frame N: c0,c1,..." lines.
/// - Later, three length-prefixed strings name the frame (x) axis, the data type
///   and the image axis, followed by the image layout: a version token, the image
///   area, the number of frames and of sub-images, the total and per-frame lengths,
///   and one line per sub-image (left, top, right, bottom, y binning, x binning).
///   This reader finds those strings by checking that the layout after them is
///   consistent, rather than by counting lines, because the number of lines before
///   them changes with every SIF version.
/// - The calibration is the line after the last "65540" calibration-version line
///   before the axis names (or the rest of a "65539" line): up to six polynomial
///   coefficients applied to 1-based pixel numbers. If that line is not numbers,
///   the next line (the older calibration field) is used. The "65540" line itself
///   holds, as single bytes, a data type and unit for the frame, data and image axes
///   in turn.
/// - After the layout come one timestamp line per frame, an optional flag line,
///   and the pixels: frames × per-frame length `Float32` values. Only this signal
///   page is read; the background and reference pages Solis can append after it
///   (each with its own header) are not.
///
/// Units: the frame axis's stored type and unit decide. The types are the Andor
/// SDK's `SaveAsCalibratedSif` data types (1 pixel, 2 wavelength, 3 Raman shift);
/// the units are stored counting from 0 where that function's list counts from 1
/// (the image axis, "Pixel number", stores unit 0, and the samples' nanometre axes,
/// checked against Solis exports, store unit 0). So wavelength unit 0 is nm, 1 µm,
/// 2 absolute cm⁻¹ (``XUnit/wavenumber``) and 3 eV (``XUnit/electronVolts``); Raman
/// shift is cm⁻¹ relative to the laser line (``XUnit/ramanShift``); other types are
/// refused with ``AndorSIFError/unsupportedXUnit(_:)``. Only a file without the
/// stored codes (an older "65539" calibration line) falls back to the axis name:
/// "Wavelength" (or "nm") is nanometres, "Raman" Raman shift, "Wavenumber" (or
/// "cm") absolute cm⁻¹, "eV" (or "Electron Volts") photon energy in eV. A
/// calibration of exactly `0 1 0 0` (pixel numbers) is refused with
/// ``AndorSIFError/uncalibrated``. Intensities are counts, so y is
/// ``YUnit/arbitrary``.
///
/// Metadata keys (omitted when absent): `sif_version`, `detector`, `detector_size`,
/// `original_file`, `acquired` (ISO 8601, UTC), `detector_temperature_c`,
/// `exposure_s`, `accumulations`, `frame_axis`, `data_type`, `image_axis`,
/// `frame_count`, `subimage_count`, `point_count`, `spectrum_count`, `x_binning`,
/// `y_binning`, `calibration_coefficients` (frame 1's when they differ per frame)
/// and `user_text`.
public enum AndorSIFReader {
    public static let fileExtension = "sif"

    public static func canRead(_ data: Data) -> Bool {
        data.prefix(signature.count).elementsEqual(signature)
    }

    /// - Parameter name: the spectra's display name, usually the file name without
    ///   its extension. With more than one spectrum, " 1", " 2", ... is appended.
    public static func read(_ data: Data, name: String) throws(AndorSIFError) -> AndorSIFFile {
        try read(bytes: [UInt8](data), name: name)
    }

    public static func read(bytes: [UInt8], name: String) throws(AndorSIFError) -> AndorSIFFile {
        guard bytes.count > signature.count, bytes.prefix(signature.count).elementsEqual(signature) else {
            throw .notSIF
        }
        do {
            return try decode(bytes, name: name)
        } catch let error as AndorSIFError {
            throw error
        } catch let error as BinaryReader.OutOfBounds {
            throw .truncated(offset: error.offset)
        } catch {
            throw .unrecognizedLayout
        }
    }

    /// The image layout that follows the axis names.
    struct Layout {
        struct SubImage {
            let left: Int
            let columns: Int
            let rows: Int
            let xBinning: Int
            let yBinning: Int
        }

        var frameAxis: String
        var dataType: String
        var imageAxis: String
        var frames: Int
        var frameLength: Int
        var subImages: [SubImage]
        /// Where the axis strings start; the calibration search stops here.
        var start: Int
        /// Where the first timestamp line starts.
        var end: Int
    }

    private static func decode(_ bytes: [UInt8], name: String) throws -> AndorSIFFile {
        var cursor = SIFCursor(bytes: bytes, position: signature.count)
        var metadata: [String: String] = [:]

        // Line 2 is a format marker; line 3 the acquisition settings.
        _ = try cursor.line()
        let version = try cursor.word()
        metadata["sif_version"] = version
        _ = try cursor.word(); _ = try cursor.word(); _ = try cursor.word()
        if let time = Double(try cursor.word()), time > 0 {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(identifier: "UTC")
            metadata["acquired"] = formatter.string(from: Date(timeIntervalSince1970: time))
        }
        metadata["detector_temperature_c"] = try cursor.word()
        let settingsLine = cursor.position
        cursor.position += 10
        _ = try cursor.word()
        if let exposure = Double(try cursor.word()) { metadata["exposure_s"] = "\(exposure)" }
        _ = try cursor.word(); _ = try cursor.word()
        metadata["accumulations"] = try cursor.word()
        cursor.position = settingsLine
        _ = try cursor.line()

        metadata["detector"] = nonEmpty(BinaryReader.decodeText(try cursor.line()))
        let width = try cursor.word(), height = try cursor.word()
        metadata["detector_size"] = "\(width) × \(height)"
        metadata["original_file"] = nonEmpty(BinaryReader.decodeText(try cursor.lengthPrefixed()))
        _ = try cursor.line()
        _ = try cursor.word()
        let userText = BinaryReader.decodeText(try cursor.lengthPrefixed())
        let headerEnd = cursor.position

        guard let layout = findLayout(bytes, from: headerEnd) else { throw AndorSIFError.unrecognizedLayout }
        metadata["frame_axis"] = nonEmpty(layout.frameAxis)
        metadata["data_type"] = nonEmpty(layout.dataType)
        metadata["image_axis"] = nonEmpty(layout.imageAxis)

        // Calibration: per frame from the user text, else the header's field.
        var perFrame: [[Double]] = []
        if userText.hasPrefix("Calibration data for") {
            // A trailing comma is allowed; an empty or non-numeric coefficient is
            // refused rather than dropped, which would shift the later ones.
            // Only the calibration records are checked; other user-text lines,
            // such as "Operator: Alice", are not coefficients and are skipped.
            for line in userText.split(whereSeparator: \.isNewline) {
                guard line.trimmingCharacters(in: .whitespaces).hasPrefix("Calibration data for"),
                      let colon = line.firstIndex(of: ":") else { continue }
                let entries = DelimitedNumbers.entries(line[line.index(after: colon)...], separator: ",")
                let numbers = entries.compactMap { Double($0) }
                guard !entries.isEmpty, numbers.count == entries.count else {
                    throw AndorSIFError.invalidCalibration(line.trimmingCharacters(in: .whitespaces))
                }
                perFrame.append(numbers)
            }
        } else if !userText.isEmpty {
            metadata["user_text"] = userText
        }
        // Per-frame calibrations must cover every frame; a short list is not filled in.
        guard perFrame.isEmpty || perFrame.count >= layout.frames else { throw AndorSIFError.uncalibrated }
        let coefficients = perFrame.first ?? calibration(bytes, from: headerEnd, to: layout.start)
        guard let coefficients, isCalibrated(coefficients) else { throw AndorSIFError.uncalibrated }
        metadata["calibration_coefficients"] = coefficients.map { "\($0)" }.joined(separator: " ")
        let xUnit = try xUnit(
            for: layout.frameAxis, stored: axisCodes(bytes, from: headerEnd, to: layout.start)
        )

        // Timestamps, an optional flag line, then the pixels.
        cursor.position = layout.end
        cursor.skipBlanks()
        for _ in 0..<layout.frames { _ = try cursor.line() }
        let beforeFlag = cursor.position
        let flag = BinaryReader.decodeText(try cursor.line())
        if flag == "1", version == "65567" {
            for _ in 0..<layout.frames { _ = try cursor.line() }
        } else if flag != "0" {
            cursor.position = beforeFlag
        }
        let dataStart = cursor.position
        let reader = BinaryReader(bytes: bytes)
        guard layout.frames <= (bytes.count - dataStart) / 4 / layout.frameLength else {
            throw AndorSIFError.truncated(offset: bytes.count)
        }

        let total = layout.frames * layout.subImages.reduce(0) { $0 + $1.rows }
        metadata["frame_count"] = "\(layout.frames)"
        metadata["subimage_count"] = "\(layout.subImages.count)"
        metadata["point_count"] = "\(layout.subImages.map(\.columns).max() ?? 0)"
        metadata["spectrum_count"] = "\(total)"
        if let first = layout.subImages.first {
            metadata["x_binning"] = "\(first.xBinning)"
            metadata["y_binning"] = "\(first.yBinning)"
        }

        var spectra: [Spectrum] = []
        spectra.reserveCapacity(total)
        var offset = dataStart
        for frame in 0..<layout.frames {
            let frameCoefficients = frame < perFrame.count ? perFrame[frame] : coefficients
            guard isCalibrated(frameCoefficients) else { throw AndorSIFError.uncalibrated }
            for sub in layout.subImages {
                // Evaluate the calibration polynomial at each bin's 1-based detector pixel
                // center: bin `column` spans `left + column * xBinning` through
                // `left + (column + 1) * xBinning - 1`.
                let x = (0..<sub.columns).map { column in
                    let pixel = Double(sub.left + column * sub.xBinning) + 0.5 * Double(sub.xBinning - 1)
                    return frameCoefficients.reversed().reduce(0) { $0 * pixel + $1 }
                }
                for _ in 0..<sub.rows {
                    let y = try reader.floats(at: offset, count: sub.columns)
                    offset += sub.columns * 4
                    do throws(SpectrumError) {
                        spectra.append(try Spectrum(
                            name: total > 1 ? "\(name) \(spectra.count + 1)" : name,
                            xValues: x, yValues: y, xUnit: xUnit, yUnit: .arbitrary
                        ))
                    } catch {
                        throw AndorSIFError.invalidSpectrum(error)
                    }
                }
            }
        }
        return AndorSIFFile(spectra: spectra, metadata: metadata)
    }

    /// Tries each line start after the header as the start of the three axis
    /// strings and keeps the first whose layout adds up.
    static func findLayout(_ bytes: [UInt8], from start: Int) -> Layout? {
        var lineStart = start
        while lineStart < bytes.count {
            if let layout = try? layout(bytes, at: lineStart) { return layout }
            guard let newline = bytes[lineStart...].firstIndex(of: 0x0A) else { return nil }
            lineStart = newline + 1
        }
        return nil
    }

    private static func layout(_ bytes: [UInt8], at start: Int) throws -> Layout {
        var cursor = SIFCursor(bytes: bytes, position: start)
        var axes: [String] = []
        for _ in 0..<3 {
            let raw = try cursor.lengthPrefixed(maximum: 256)
            guard !raw.contains(0) else { throw AndorSIFError.unrecognizedLayout }
            axes.append(BinaryReader.decodeText(raw))
        }
        func int() throws -> Int {
            guard let value = Int(try cursor.word()) else { throw AndorSIFError.unrecognizedLayout }
            return value
        }
        _ = try int()
        for _ in 0..<4 { _ = try int() }
        let frames = try int(), subImageCount = try int(), totalLength = try int(), frameLength = try int()
        guard frames > 0, subImageCount > 0, subImageCount <= 1024, frameLength > 0,
              frames <= Int(Int32.max) / frameLength, totalLength == frames * frameLength else {
            throw AndorSIFError.unrecognizedLayout
        }
        var subImages: [Layout.SubImage] = []
        for _ in 0..<subImageCount {
            _ = try int()
            let left = try int(), top = try int(), right = try int(), bottom = try int()
            let yBinning = try int(), xBinning = try int()
            // Sensor coordinates are small; the bound also keeps the sums below from overflowing.
            let limit = 1 << 20
            guard [left, top, right, bottom, xBinning, yBinning].allSatisfy({ (0...limit).contains($0) }),
                  left >= 1, xBinning > 0, yBinning > 0, right >= left, top >= bottom else { throw AndorSIFError.unrecognizedLayout }
            let columns = (right - left + 1) / xBinning, rows = (top - bottom + 1) / yBinning
            guard columns > 0, rows > 0 else { throw AndorSIFError.unrecognizedLayout }
            subImages.append(.init(left: left, columns: columns, rows: rows, xBinning: xBinning, yBinning: yBinning))
            // Solis writes more fields after x binning; skip them, unless the binning
            // ended the line (its newline is then already consumed).
            if bytes[cursor.position - 1] != 0x0A { _ = try cursor.line() }
        }
        guard subImages.reduce(0, { $0 + $1.columns * $1.rows }) == frameLength else {
            throw AndorSIFError.unrecognizedLayout
        }
        return Layout(
            frameAxis: axes[0], dataType: axes[1], imageAxis: axes[2], frames: frames,
            frameLength: frameLength, subImages: subImages, start: start, end: cursor.position
        )
    }

    /// The calibration coefficients in the lines between the header and the axis
    /// names (see the type's documentation).
    static func calibration(_ bytes: [UInt8], from start: Int, to end: Int) -> [Double]? {
        let lines = bytes[start..<end].split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        guard let index = lines.lastIndex(where: { $0.hasPrefix("65540") || $0.hasPrefix("65539 ") }) else { return nil }
        let candidates: [String]
        if lines[index].hasPrefix("65540") {
            candidates = Array(lines[(index + 1)...].prefix(2))
        } else {
            candidates = [String(lines[index].dropFirst(6))] + Array(lines[(index + 1)...].prefix(1))
        }
        for candidate in candidates {
            let parts = candidate.split(separator: " ")
            let numbers = parts.compactMap { Double($0) }
            if !numbers.isEmpty, numbers.count == parts.count, numbers.count <= 6, numbers.allSatisfy(\.isFinite) {
                return numbers
            }
        }
        return nil
    }

    /// The frame axis's (data type, unit) bytes from the last "65540" line before
    /// the axis names, or nil when there is none or it does not hold single bytes.
    static func axisCodes(_ bytes: [UInt8], from start: Int, to end: Int) -> (type: UInt8, unit: UInt8)? {
        let lines = bytes[start..<end].split(separator: 0x0A, omittingEmptySubsequences: false)
        let prefix = Array("65540 ".utf8)
        guard let line = lines.last(where: { $0.starts(with: prefix) }) else { return nil }
        let fields = line.dropFirst(prefix.count).split(separator: 0x20)
        guard fields.count >= 2, fields.prefix(2).allSatisfy({ $0.count == 1 && $0.first! < 0x20 }) else { return nil }
        return (fields[fields.startIndex].first!, fields[fields.startIndex + 1].first!)
    }

    /// False for no coefficients or the pixel-number identity `0 1 0 0`.
    private static func isCalibrated(_ coefficients: [Double]) -> Bool {
        guard coefficients.count >= 2, coefficients.dropFirst().contains(where: { $0 != 0 }) else { return false }
        let identity = coefficients[0] == 0 && coefficients[1] == 1 && coefficients.dropFirst(2).allSatisfy { $0 == 0 }
        return !identity
    }

    static func xUnit(for axis: String, stored: (type: UInt8, unit: UInt8)?) throws(AndorSIFError) -> XUnit {
        if let stored {
            switch (stored.type, stored.unit) {
            case (2, 0): return .wavelengthNanometers
            case (2, 1): return .wavelengthMicrometers
            case (2, 2): return .wavenumber
            case (2, 3): return .electronVolts
            case (3, _): return .ramanShift
            default: throw .unsupportedXUnit("\(axis) (type \(stored.type), unit \(stored.unit))")
            }
        }
        let name = axis.lowercased()
        if name.contains("raman") { return .ramanShift }
        if name.contains("wavenumber") || name.contains("cm") { return .wavenumber }
        if name.contains("electron volt") || name.contains("electronvolt")
            || name.split(whereSeparator: { !$0.isLetter }).contains("ev") {
            return .electronVolts
        }
        if name.contains("wavelength") || name.contains("nm") { return .wavelengthNanometers }
        throw .unsupportedXUnit(axis)
    }

    private static func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }

    private static let signature = Array("Andor Technology Multi-Channel File\n".utf8)
}
