import Foundation

// Band shapes for peak fitting (D07). Every shape is written in terms of the same
// four parameters so the user can switch a component's model without re-seeding:
//
//   center c, height h (peak top above the baseline), fwhm w, mixing η (pseudo-Voigt only)
//
//   Gaussian      G(x) = h · exp(−4 ln2 · (x − c)² / w²)
//   Lorentzian    L(x) = h / (1 + 4 (x − c)² / w²)
//   pseudo-Voigt  V(x) = η · L(x) + (1 − η) · G(x), with the same h and w in both
//
// A pseudo-Voigt is a weighted sum, not the true Voigt convolution; at the same
// FWHM it is within about 1 % of a Voigt's height (D07 keeps true Voigt for later).

/// The four parameters of one band, in the spectrum's units.
public struct PeakShapeParameters: Sendable, Hashable, Codable {
    public var center: Double
    public var height: Double
    /// Full width at half maximum, in x units. Must be positive.
    public var fwhm: Double
    /// Lorentzian fraction of a pseudo-Voigt, 0 (pure Gaussian) to 1 (pure Lorentzian).
    /// Ignored by the Gaussian and Lorentzian models.
    public var mixing: Double

    public init(center: Double, height: Double, fwhm: Double, mixing: Double = 0.5) {
        self.center = center
        self.height = height
        self.fwhm = fwhm
        self.mixing = mixing
    }

    public subscript(parameter: FitParameter) -> Double {
        get {
            switch parameter {
            case .center: center
            case .height: height
            case .fwhm: fwhm
            case .mixing: mixing
            }
        }
        set {
            switch parameter {
            case .center: center = newValue
            case .height: height = newValue
            case .fwhm: fwhm = newValue
            case .mixing: mixing = newValue
            }
        }
    }
}

/// 4 ln 2, the Gaussian exponent factor when the width is given as a FWHM.
private let gaussianFactor = 4 * log(2.0)

extension PeakModel {
    /// The parameters this model uses, in a fixed order.
    public var parameters: [FitParameter] {
        switch self {
        case .gaussian, .lorentzian: [.center, .height, .fwhm]
        case .pseudoVoigt: [.center, .height, .fwhm, .mixing]
        }
    }

    /// y of this band at `x`.
    public func value(at x: Double, _ p: PeakShapeParameters) -> Double {
        let u = (x - p.center) / p.fwhm
        switch self {
        case .gaussian:
            return p.height * exp(-gaussianFactor * u * u)
        case .lorentzian:
            return p.height / (1 + 4 * u * u)
        case .pseudoVoigt:
            let g = exp(-gaussianFactor * u * u)
            let l = 1 / (1 + 4 * u * u)
            return p.height * (p.mixing * l + (1 - p.mixing) * g)
        }
    }

    /// y at `x` and its partial derivative with respect to each parameter in
    /// ``parameters``, in that order. The fitter uses these instead of finite
    /// differences, so steps and uncertainties do not depend on a step size.
    public func valueAndGradient(at x: Double, _ p: PeakShapeParameters) -> (value: Double, gradient: [Double]) {
        let w = p.fwhm
        let u = (x - p.center) / w
        let g = exp(-gaussianFactor * u * u)
        let l = 1 / (1 + 4 * u * u)
        // ∂/∂c and ∂/∂w of each unit-height shape.
        let gdc = g * 2 * gaussianFactor * u / w
        let gdw = g * 2 * gaussianFactor * u * u / w
        let ldc = l * l * 8 * u / w
        let ldw = l * l * 8 * u * u / w
        let h = p.height
        switch self {
        case .gaussian:
            return (h * g, [h * gdc, g, h * gdw])
        case .lorentzian:
            return (h * l, [h * ldc, l, h * ldw])
        case .pseudoVoigt:
            let eta = p.mixing
            let shape = eta * l + (1 - eta) * g
            return (
                h * shape,
                [
                    h * (eta * ldc + (1 - eta) * gdc),
                    shape,
                    h * (eta * ldw + (1 - eta) * gdw),
                    h * (l - g),
                ]
            )
        }
    }

    /// Area under the whole band from −∞ to +∞, in y·x units.
    ///
    /// Gaussian: h·w·√(π / (4 ln 2)) ≈ 1.0645·h·w. Lorentzian: h·w·π/2 ≈ 1.5708·h·w.
    /// The Lorentzian's tails are long, so the area inside a finite fit range is
    /// noticeably smaller (about 87 % within ±5 FWHM of the center).
    public func area(_ p: PeakShapeParameters) -> Double {
        let gaussian = p.height * p.fwhm * (Double.pi / gaussianFactor).squareRoot()
        let lorentzian = p.height * p.fwhm * Double.pi / 2
        switch self {
        case .gaussian: return gaussian
        case .lorentzian: return lorentzian
        case .pseudoVoigt: return p.mixing * lorentzian + (1 - p.mixing) * gaussian
        }
    }
}

extension FitComponent {
    /// This component's parameters, filling a missing mixing value with 0.5.
    /// Returns nil when center, height or fwhm is missing.
    public var shapeParameters: PeakShapeParameters? {
        guard let center = values[.center], let height = values[.height], let fwhm = values[.fwhm] else {
            return nil
        }
        return PeakShapeParameters(center: center, height: height, fwhm: fwhm, mixing: values[.mixing] ?? 0.5)
    }

    /// y of this component at `x`, or nil when a required value is missing.
    public func value(at x: Double) -> Double? {
        shapeParameters.map { model.value(at: x, $0) }
    }

    /// Area of the whole band (see ``PeakModel/area(_:)``), or nil when a required value is missing.
    public var area: Double? {
        shapeParameters.map { model.area($0) }
    }
}

extension FitResult {
    /// Sum of all components at `x`, without any fitted baseline. The plot draws
    /// this as the total fit curve and each component's ``FitComponent/value(at:)``
    /// as the component curves.
    public func modelValue(at x: Double) -> Double {
        components.reduce(0) { $0 + ($1.value(at: x) ?? 0) }
    }

    /// Components plus the fitted baseline at `x`: the curve compared with the data.
    public func totalValue(at x: Double) -> Double {
        modelValue(at: x) + (baseline?.value(at: x) ?? 0)
    }
}
