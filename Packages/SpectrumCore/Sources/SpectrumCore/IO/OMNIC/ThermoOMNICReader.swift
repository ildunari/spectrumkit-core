// Layout ported in part from SpectroChemPy (https://github.com/spectrochempy/spectrochempy),
// spectrochempy/core/readers/read_omnic.py, version 1.1.2.
// Copyright (©) 2014-2026 Laboratoire Catalyse et Spectrochimie (LCS), Caen, France.
// CeCILL-B license; see NOTICE at the repo root.

import Foundation

/// A decoded Thermo OMNIC file: one spectrum for `.spa`, one per member for `.spg`.
public struct ThermoOMNICFile: Sendable, Hashable {
    public let spectra: [Spectrum]
    /// Keys are listed on ``ThermoOMNICReader``. For a group file the per-spectrum
    /// values (title, date) come from the first spectrum, and `spectrum_titles`
    /// lists every member.
    public let metadata: [String: String]
}

public enum ThermoOMNICError: Error, Equatable, Sendable {
    /// The file does not start with "Spectral Data File".
    case notOMNIC
    /// A directory entry or data array runs past the end of the file.
    case truncated(offset: Int)
    /// No spectrum header (key 2) or intensity block (key 3) was found.
    case noSpectrum
    /// The spectrum header's point count disagrees with the length of its
    /// intensity block, which should hold exactly `declared` `Float32` values.
    case pointCountMismatch(declared: Int, blockBytes: Int)
    /// The x axis is in a unit ``XUnit`` does not cover (data points, ...).
    case unsupportedXUnit(String)
    case invalidSpectrum(SpectrumError)
}

/// Decodes Thermo Fisher OMNIC spectrum files (`.spa`) and spectrum groups (`.spg`).
///
/// Layout, as documented by SpectroChemPy and confirmed on the samples in
/// `TestData/spectra/thermo-omnic-spa/` and `thermo-omnic-spg/`:
/// - Bytes 0–17 read "Spectral Data File". The file name it was saved under is a
///   256-byte text field at byte 30; the acquisition time is a `UInt32` at byte 296,
///   in seconds since 1899-12-31 00:00 UTC.
/// - A directory starts at byte 304: `UInt16` count at byte 294, then 16-byte entries
///   of a key byte, a `UInt32` offset (byte 2) and a `UInt32` length (byte 6).
/// - Key 2 is the spectrum header: point count (`UInt32` at +4), x unit code (+8),
///   y unit code (+12), then the x value of the first stored point (`Float32` at
///   +16) and of the last (+20). Scan counts sit at +36 (sample) and +52 (background).
/// - Key 3 is the intensities, `Float32`, in the same order as the x values.
/// - Key 27 is the processing history text; key 107 (group files) is each
///   spectrum's title with its acquisition time 256 bytes later.
/// - A `.spg` group repeats keys 2, 3 and 107 once per spectrum, in order.
///
/// Units: x code 1 is wavenumber, 3 nanometres, 4 micrometres, 32 Raman shift (cm⁻¹).
/// Y code 17 is absorbance, 16 percent transmittance; other codes are arbitrary,
/// with OMNIC's name kept in `y_type`.
///
/// Metadata keys (omitted when absent): `title`, `acquired` (ISO 8601, UTC),
/// `x_type`, `y_type`, `point_count`, `sample_scans`, `background_scans`,
/// `history`, `spectrum_count` and `spectrum_titles` (group files).
public enum ThermoOMNICReader {
    public static let fileExtensions = ["spa", "spg"]

    public static func canRead(_ data: Data) -> Bool {
        data.prefix(signature.count).elementsEqual(signature)
    }

    /// - Parameter name: the spectra's display name, usually the file name without
    ///   its extension. In a group, each spectrum uses its own title when it has one.
    public static func read(_ data: Data, name: String) throws(ThermoOMNICError) -> ThermoOMNICFile {
        try read(bytes: [UInt8](data), name: name)
    }

    public static func read(bytes: [UInt8], name: String) throws(ThermoOMNICError) -> ThermoOMNICFile {
        guard bytes.count >= directoryStart, bytes.prefix(signature.count).elementsEqual(signature) else {
            throw .notOMNIC
        }
        let reader = BinaryReader(bytes: bytes)
        do {
            return try decode(reader, name: name)
        } catch let error as ThermoOMNICError {
            throw error
        } catch let error as BinaryReader.OutOfBounds {
            throw .truncated(offset: error.offset)
        } catch {
            throw .notOMNIC
        }
    }

    private struct Entry {
        let key: UInt8
        let offset: Int
        let length: Int
    }

    private static func decode(_ reader: BinaryReader, name: String) throws -> ThermoOMNICFile {
        let count = Int(try reader.uint16(at: 294))
        var entries: [Entry] = []
        for index in 0..<count {
            let at = directoryStart + index * 16
            entries.append(Entry(
                key: try reader.uint8(at: at),
                offset: Int(try reader.uint32(at: at + 2)),
                length: Int(try reader.uint32(at: at + 6))
            ))
        }
        let headers = entries.filter { $0.key == Key.header }
        let intensities = entries.filter { $0.key == Key.intensities }
        let titles = entries.filter { $0.key == Key.title }
        guard !headers.isEmpty, headers.count == intensities.count else { throw ThermoOMNICError.noSpectrum }

        var metadata: [String: String] = [:]
        let fileTitle = try reader.string(at: 30, length: 256)
        if !fileTitle.isEmpty { metadata["title"] = fileTitle }
        if let acquired = timestamp(try reader.uint32(at: 296)) { metadata["acquired"] = acquired }
        if let history = entries.first(where: { $0.key == Key.history }),
           history.offset >= 0, history.offset < reader.count, history.length > 0 {
            let text = try reader.string(at: history.offset, length: min(history.length, reader.count - history.offset))
            if !text.isEmpty { metadata["history"] = text }
        }

        // Intensity blocks must lie inside the file and, together, fit in it once,
        // so overlapping directory entries cannot multiply a small file's data.
        var intensityBytes = 0
        for block in intensities {
            guard block.offset <= reader.count - block.length else {
                throw ThermoOMNICError.truncated(offset: block.offset)
            }
            intensityBytes += block.length
            guard intensityBytes <= reader.count else { throw ThermoOMNICError.truncated(offset: block.offset) }
        }

        var spectra: [Spectrum] = []
        var spectrumTitles: [String] = []
        for (index, header) in headers.enumerated() {
            let base = header.offset
            let points = Int(try reader.uint32(at: base + 4))
            let xCode = try reader.uint8(at: base + 8)
            let yCode = try reader.uint8(at: base + 12)
            let first = Double(try reader.float(at: base + 16))
            let last = Double(try reader.float(at: base + 20))
            if index == 0 {
                metadata["point_count"] = "\(points)"
                metadata["x_type"] = xTypes[xCode]?.label ?? "code \(xCode)"
                metadata["y_type"] = yTypes[yCode]?.label ?? "code \(yCode)"
                metadata["sample_scans"] = "\(try reader.uint32(at: base + 36))"
                metadata["background_scans"] = "\(try reader.uint32(at: base + 52))"
            }
            guard let xUnit = xTypes[xCode]?.unit else {
                throw ThermoOMNICError.unsupportedXUnit(xTypes[xCode]?.label ?? "code \(xCode)")
            }
            let yUnit = yTypes[yCode]?.unit ?? .arbitrary

            let block = intensities[index]
            // The header's count and the block's length agree in every sample file.
            // A disagreement means a damaged file: refuse it rather than silently
            // dropping points, and check before building either array.
            guard points > 0 else { throw ThermoOMNICError.noSpectrum }
            guard block.length == points * 4 else {
                throw ThermoOMNICError.pointCountMismatch(declared: points, blockBytes: block.length)
            }
            let y = try reader.floats(at: block.offset, count: points)
            let x = linearlySpaced(from: first, to: last, count: points)

            var spectrumName = name
            if headers.count > 1 {
                let title = index < titles.count ? try reader.string(at: titles[index].offset, length: 256) : ""
                spectrumTitles.append(title)
                spectrumName = title.isEmpty ? "\(name) \(index + 1)" : title
            }
            do throws(SpectrumError) {
                spectra.append(try Spectrum(name: spectrumName, xValues: x, yValues: y, xUnit: xUnit, yUnit: yUnit))
            } catch {
                throw ThermoOMNICError.invalidSpectrum(error)
            }
        }
        if headers.count > 1 {
            metadata["spectrum_count"] = "\(headers.count)"
            metadata["spectrum_titles"] = spectrumTitles.joined(separator: "\n")
            if let first = titles.first, let acquired = timestamp(try reader.uint32(at: first.offset + 256)) {
                metadata["acquired"] = acquired
            }
        }
        return ThermoOMNICFile(spectra: spectra, metadata: metadata)
    }

    /// Seconds since 1899-12-31 00:00 UTC, as ISO 8601. Zero means no date.
    static func timestamp(_ seconds: UInt32) -> String? {
        guard seconds > 0 else { return nil }
        // 1899-12-31 is 25 568 days before the Unix epoch.
        let date = Date(timeIntervalSince1970: Double(seconds) - 25_568 * 86_400)
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    private enum Key {
        static let header: UInt8 = 2
        static let intensities: UInt8 = 3
        static let history: UInt8 = 27
        static let title: UInt8 = 107
    }

    private static let signature = Array("Spectral Data File".utf8)
    private static let directoryStart = 304

    private static let xTypes: [UInt8: (label: String, unit: XUnit?)] = [
        1: ("Wavenumbers (cm-1)", .wavenumber),
        2: ("Data points", .pixel),
        3: ("Wavelength (nm)", .wavelengthNanometers),
        4: ("Wavelength (um)", .wavelengthMicrometers),
        32: ("Raman shift (cm-1)", .ramanShift),
    ]

    private static let yTypes: [UInt8: (label: String, unit: YUnit)] = [
        11: ("Reflectance (%)", .reflectancePercent),
        12: ("Log(1/R)", .arbitrary),
        15: ("Single beam", .arbitrary),
        16: ("Transmittance (%)", .transmittancePercent),
        17: ("Absorbance", .absorbance),
        20: ("Kubelka-Munk", .kubelkaMunk),
        21: ("Reflectance", .arbitrary),
        22: ("Volts", .arbitrary),
        26: ("Photoacoustic", .arbitrary),
        31: ("Raman intensity", .arbitrary),
    ]
}
