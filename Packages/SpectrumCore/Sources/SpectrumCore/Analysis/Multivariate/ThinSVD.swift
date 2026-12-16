import Foundation

/// Thin singular value decomposition A = U·diag(σ)·Vᵀ of an n×p matrix by one-sided
/// (Hestenes) Jacobi rotations, in portable Swift.
///
/// The rotations orthogonalize the shorter side's vectors directly: the n rows when
/// n ≤ p (the usual spectra case, few samples and thousands of channels), else the p
/// columns. Neither AᵀA (channels × channels) nor AAᵀ is formed, so precision is not
/// lost to squaring the condition number. Work is about 3·m²·L multiply-adds per
/// sweep for m vectors of length L, with typically 6–12 sweeps.
///
/// Reference: Demmel & Veselić, "Jacobi's method is more accurate than QR",
/// SIAM J. Matrix Anal. Appl. 13 (1992) 1204.
struct ThinSVD {
    /// Singular values, descending; length min(n, p).
    let singularValues: [Double]
    /// Left singular vectors uₐ (length n), one per singular value.
    let left: [[Double]]
    /// Right singular vectors vₐ (length p), one per singular value. Vectors for a
    /// zero singular value are left as zeros.
    let right: [[Double]]

    static let maximumSweeps = 80

    init(rows a: [[Double]]) throws(PCAError) {
        let n = a.count
        let p = a[0].count
        if n <= p {
            let jacobi = try Self.orthogonalize(a)
            // Rows of GᵀA are σₐvₐᵀ; columns of G are uₐ.
            self.init(sorting: jacobi.norms, left: jacobi.rotation, right: jacobi.unitVectors)
        } else {
            let columns = (0..<p).map { j in a.map { $0[j] } }
            let jacobi = try Self.orthogonalize(columns)
            // Columns of AG are σₐuₐ; columns of G are vₐ.
            self.init(sorting: jacobi.norms, left: jacobi.unitVectors, right: jacobi.rotation)
        }
    }

    private init(sorting norms: [Double], left: [[Double]], right: [[Double]]) {
        let order = norms.indices.sorted { norms[$0] > norms[$1] || (norms[$0] == norms[$1] && $0 < $1) }
        singularValues = order.map { norms[$0] }
        self.left = order.map { left[$0] }
        self.right = order.map { right[$0] }
    }

    /// Rotates pairs of `vectors` until all are mutually orthogonal. Returns their
    /// norms, the normalized vectors and, for each vector k, column k of the
    /// accumulated orthogonal rotation G (so the result is Gᵀ·vectors).
    private static func orthogonalize(
        _ vectors: [[Double]]
    ) throws(PCAError) -> (norms: [Double], unitVectors: [[Double]], rotation: [[Double]]) {
        let m = vectors.count
        let length = vectors[0].count
        var b = vectors.flatMap { $0 }
        var g = [Double](repeating: 0, count: m * m)
        for k in 0..<m { g[k * m + k] = 1 }
        let tolerance = 1e-15 * Double(max(m, 1)).squareRoot()
        // A vector this small against the whole matrix is rounding noise (a rank the
        // data do not have); rotating it would chase that noise.
        let floor = b.reduce(0) { $0 + $1 * $1 } * 1e-30
        var converged = false
        var sweeps = 0
        b.withUnsafeMutableBufferPointer { b in
            g.withUnsafeMutableBufferPointer { g in
                while !converged && sweeps < maximumSweeps {
                    if Task.isCancelled { return }
                    sweeps += 1
                    converged = true
                    for i in 0..<(m - 1) {
                        for j in (i + 1)..<m {
                            if rotate(b, i: i, j: j, length: length, g: g, m: m, tolerance: tolerance, floor: floor) {
                                converged = false
                            }
                        }
                    }
                }
            }
        }
        if Task.isCancelled { throw .cancelled }
        guard converged else { throw .didNotConverge }
        var norms: [Double] = []
        var unit: [[Double]] = []
        for k in 0..<m {
            let row = Array(b[(k * length)..<(k * length + length)])
            let norm = row.reduce(0) { $0 + $1 * $1 }.squareRoot()
            norms.append(norm)
            unit.append(norm > 0 ? row.map { $0 / norm } : [Double](repeating: 0, count: length))
        }
        // G is stored row-major with vector k's rotation in column k.
        let rotation = (0..<m).map { k in (0..<m).map { g[$0 * m + k] } }
        return (norms, unit, rotation)
    }

    /// One Jacobi rotation of vectors i and j (Golub & Van Loan, 4th ed., §8.6.3).
    /// Returns false when they are already orthogonal to `tolerance`.
    private static func rotate(
        _ b: UnsafeMutableBufferPointer<Double>, i: Int, j: Int, length: Int,
        g: UnsafeMutableBufferPointer<Double>, m: Int, tolerance: Double, floor: Double
    ) -> Bool {
        let ri = i * length, rj = j * length
        var alpha = 0.0, beta = 0.0, gamma = 0.0
        for k in 0..<length {
            let x = b[ri + k], y = b[rj + k]
            alpha += x * x
            beta += y * y
            gamma += x * y
        }
        guard alpha > floor, beta > floor, abs(gamma) > tolerance * (alpha * beta).squareRoot() else { return false }
        let zeta = (beta - alpha) / (2 * gamma)
        let t = (zeta >= 0 ? 1.0 : -1.0) / (abs(zeta) + (1 + zeta * zeta).squareRoot())
        let c = 1 / (1 + t * t).squareRoot()
        let s = c * t
        for k in 0..<length {
            let x = b[ri + k], y = b[rj + k]
            b[ri + k] = c * x - s * y
            b[rj + k] = s * x + c * y
        }
        for r in 0..<m {
            let x = g[r * m + i], y = g[r * m + j]
            g[r * m + i] = c * x - s * y
            g[r * m + j] = s * x + c * y
        }
        return true
    }
}
