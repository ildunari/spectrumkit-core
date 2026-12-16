import Foundation

/// Reads little-endian numbers and text out of a byte array at explicit offsets,
/// for the binary instrument formats (SPC, OPUS, OMNIC, WDF, SPE, SIF).
///
/// Every read is bounds checked, so a truncated or corrupt file turns into
/// ``BinaryReader/OutOfBounds`` instead of a crash. Each format reader maps that
/// error to its own "file ends early" case.
struct BinaryReader {
    struct OutOfBounds: Error, Equatable {
        let offset: Int
    }

    let bytes: [UInt8]

    var count: Int { bytes.count }

    func uint8(at offset: Int) throws(OutOfBounds) -> UInt8 {
        try checkBounds(offset, length: 1)
        return bytes[offset]
    }

    func int8(at offset: Int) throws(OutOfBounds) -> Int8 {
        Int8(bitPattern: try uint8(at: offset))
    }

    func uint16(at offset: Int) throws(OutOfBounds) -> UInt16 {
        try UInt16(littleEndian: load(at: offset))
    }

    func int16(at offset: Int) throws(OutOfBounds) -> Int16 {
        try Int16(littleEndian: load(at: offset))
    }

    func uint32(at offset: Int) throws(OutOfBounds) -> UInt32 {
        try UInt32(littleEndian: load(at: offset))
    }

    func int32(at offset: Int) throws(OutOfBounds) -> Int32 {
        try Int32(littleEndian: load(at: offset))
    }

    func uint64(at offset: Int) throws(OutOfBounds) -> UInt64 {
        try UInt64(littleEndian: load(at: offset))
    }

    func float(at offset: Int) throws(OutOfBounds) -> Float {
        let bits: UInt32 = try load(at: offset)
        return Float(bitPattern: UInt32(littleEndian: bits))
    }

    func double(at offset: Int) throws(OutOfBounds) -> Double {
        let bits: UInt64 = try load(at: offset)
        return Double(bitPattern: UInt64(littleEndian: bits))
    }

    /// `count` consecutive little-endian `Float32` values, widened to `Double`.
    func floats(at offset: Int, count: Int) throws(OutOfBounds) -> [Double] {
        try checkBounds(offset, length: count * 4)
        return bytes.withUnsafeBytes { raw in
            (0..<count).map { index in
                let bits = raw.loadUnaligned(fromByteOffset: offset + index * 4, as: UInt32.self)
                return Double(Float(bitPattern: UInt32(littleEndian: bits)))
            }
        }
    }

    func slice(_ offset: Int, length: Int) throws(OutOfBounds) -> ArraySlice<UInt8> {
        try checkBounds(offset, length: length)
        return bytes[offset..<(offset + length)]
    }

    /// Text in a fixed-size field, cut at the first NUL and trimmed. Decoded as
    /// UTF-8, falling back to Latin-1 (Windows instrument software often writes
    /// code-page text) so odd bytes never stop an import.
    func string(at offset: Int, length: Int) throws(OutOfBounds) -> String {
        let raw = try slice(offset, length: length)
        let end = raw.firstIndex(of: 0) ?? raw.endIndex
        return Self.decodeText(raw[raw.startIndex..<end])
    }

    /// Text from `offset` up to the next NUL or `limit` bytes, whichever comes first.
    func nulTerminatedString(at offset: Int, limit: Int) throws(OutOfBounds) -> String {
        try checkBounds(offset, length: 0)
        let length = min(limit, bytes.count - offset)
        return try string(at: offset, length: length)
    }

    static func decodeText(_ raw: ArraySlice<UInt8>) -> String {
        let text = String(validating: raw, as: UTF8.self)
            ?? String(raw.map { Character(Unicode.Scalar($0)) })
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    }

    private func load<T: FixedWidthInteger>(at offset: Int) throws(OutOfBounds) -> T {
        try checkBounds(offset, length: MemoryLayout<T>.size)
        return bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }

    private func checkBounds(_ offset: Int, length: Int) throws(OutOfBounds) {
        guard offset >= 0, length >= 0, offset <= bytes.count - length else {
            throw OutOfBounds(offset: offset)
        }
    }
}

/// `count` values from `first` to `last` inclusive, computed like NumPy's
/// `linspace` (start plus index times step, last value set exactly), which is how
/// the reference Python readers rebuild evenly spaced x axes.
func linearlySpaced(from first: Double, to last: Double, count: Int) -> [Double] {
    guard count > 1 else { return count == 1 ? [first] : [] }
    let step = (last - first) / Double(count - 1)
    var values = (0..<count).map { first + Double($0) * step }
    values[count - 1] = last
    return values
}

/// Shared rule for transmittance stored as a fraction: ``YUnit/transmittancePercent``
/// runs from 0 to 100, so values that all sit at or below 2 are multiplied by 100.
/// Returns the values and whether they were scaled. Same rule as the JCAMP-DX reader.
func transmittanceAsPercent(_ values: [Double]) -> (values: [Double], scaled: Bool) {
    guard let peak = values.lazy.map(abs).max(), peak <= 2 else { return (values, false) }
    return (values.map { $0 * 100 }, true)
}
