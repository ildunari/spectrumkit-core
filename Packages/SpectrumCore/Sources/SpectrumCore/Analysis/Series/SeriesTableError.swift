import Foundation

/// Why a series table cannot be built at all. A band that cannot be measured on one
/// spectrum is not an error: its cell is not assessed (``SeriesCell/notAssessed``).
public enum SeriesTableError: Error, Equatable, Sendable, CustomStringConvertible {
    /// No spectra were given.
    case noSpectra
    /// No bands were declared.
    case noBands
    /// A band's range has no width or a non-finite end.
    case invalidBand(name: String)
    /// A spectrum's coordinate is not a finite number.
    case nonFiniteCoordinate(name: String)
    /// The spectra do not share one x unit and one y unit. A band range in one unit
    /// means something else in another, and areas in %T and absorbance do not compare,
    /// so the table refuses rather than mixing them. Each list names every unit found.
    case mixedUnits(x: [String], y: [String])
    /// A saved table was written by a newer SpectrumKit.
    case unsupportedFormatVersion(Int)

    public var description: String {
        switch self {
        case .noSpectra: "A series needs at least one spectrum."
        case .noBands: "Declare at least one band to measure."
        case let .invalidBand(name): "The band \(name) needs two different, finite ends."
        case let .nonFiniteCoordinate(name): "The coordinate of \"\(name)\" is not a finite number."
        case let .mixedUnits(x, y):
            "The spectra mix units (x: \(x.joined(separator: ", ")); y: \(y.joined(separator: ", "))). "
                + "Convert them to one x and one y unit first; a series table does not compare bands across units."
        case let .unsupportedFormatVersion(version):
            "This series table has format version \(version); this SpectrumKit reads up to \(SeriesTable.currentFormatVersion)."
        }
    }
}
