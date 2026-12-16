import Foundation

extension GalacticSPCReader {
    // TALABS overrides the enums one slot at a time; only an empty slot falls
    // back. Source: https://github.com/colinbz/spc-sdk/blob/master/SPC.H
    static func xUnit(for type: UInt8, label: String?) throws(GalacticSPCError) -> XUnit {
        if let label, !label.isEmpty {
            switch normalizedUnitLabel(label) {
            case "1CM", "CM1", "CM^1", "CM⁻¹", "WAVENUMBER", "WAVENUMBERS",
                 "WAVENUMBER(CM1)", "WAVENUMBERS(CM1)", "WAVENUMBER(1CM)", "WAVENUMBERS(1CM)":
                return .wavenumber
            case "RAMANSHIFT", "RAMANSHIFT(CM1)", "RAMANSHIFT(CM⁻¹)", "RAMANSHIFT(1CM)":
                return .ramanShift
            case "PIXEL", "PIXELS", "DIODENUMBER": return .pixel
            case "NM", "NANOMETERS", "NANOMETRES", "NANOMETERS(NM)", "WAVELENGTH(NM)":
                return .wavelengthNanometers
            case "UM", "µM", "ΜM", "MICROMETERS", "MICROMETRES", "MICRONS", "MICROMETERS(UM)", "WAVELENGTH(UM)":
                return .wavelengthMicrometers
            case "EV", "ELECTRONVOLTS", "ELECTRONVOLT", "ELECTRONVOLTS(EV)", "ENERGY(EV)": return .electronVolts
            case "KEV", "KILOELECTRONVOLTS", "KILOELECTRONVOLT", "ENERGY(KEV)": return .kiloElectronVolts
            case "THZ", "TERAHERTZ", "FREQUENCY(THZ)": return .terahertz
            default: throw .unsupportedXUnit(label)
            }
        }
        switch type {
        case 1: return .wavenumber
        case 13: return .ramanShift
        case 16: return .pixel
        case 2: return .wavelengthMicrometers
        case 3: return .wavelengthNanometers
        case 14: return .electronVolts // XEV
        default: throw .unsupportedXUnit(xTypeLabel(type))
        }
    }

    enum TransmissionScale { case unspecified, fraction, percent }

    static func yInterpretation(for type: UInt8, label: String?) -> (unit: YUnit, scale: TransmissionScale) {
        guard let label, !label.isEmpty else { return (yUnit(for: type), .unspecified) }
        switch normalizedUnitLabel(label) {
        case "A", "ABS", "ABSORBANCE": return (.absorbance, .unspecified)
        case "%T", "T%", "%TRANSMITTANCE", "%TRANSMISSION", "TRANSMITTANCE(%)", "TRANSMISSION(%)",
             "PERCENTTRANSMITTANCE", "PERCENTTRANSMISSION", "TRANSMITTANCEPERCENT", "TRANSMISSIONPERCENT":
            return (.transmittancePercent, .percent)
        case "FRACTIONALTRANSMITTANCE", "FRACTIONALTRANSMISSION", "TRANSMITTANCE(FRACTION)", "TRANSMISSION(FRACTION)",
             "TRANSMITTANCE(01)", "TRANSMISSION(01)":
            return (.transmittancePercent, .fraction)
        case "T", "TRANSMITTANCE", "TRANSMISSION": return (.transmittancePercent, .unspecified)
        case "%R", "R%", "%REFLECTANCE", "REFLECTANCE(%)", "PERCENTREFLECTANCE", "REFLECTANCEPERCENT":
            return (.reflectancePercent, .percent)
        case "KUBELKAMUNK", "KUBELKAMONK", "F(R)": return (.kubelkaMunk, .unspecified)
        // Unknown Y labels are kept as arbitrary intensity, never interpreted by
        // an inactive enum. Their original spelling remains in the metadata.
        default: return (.arbitrary, .unspecified)
        }
    }

    static func yUnit(for type: UInt8) -> YUnit {
        switch type {
        case 2: .absorbance
        case 3: .kubelkaMunk
        case 128: .transmittancePercent
        default: .arbitrary
        }
    }

    private static func normalizedUnitLabel(_ label: String) -> String {
        String(label.uppercased().filter { !$0.isWhitespace && !"-/_".contains($0) })
    }
}
