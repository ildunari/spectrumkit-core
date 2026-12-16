// Ported in part from specio (https://github.com/paris-saclay-cds/specio),
// specio/plugins/sp.py at 6a440c81da851f446bc619f8744e6d7dc9d9fb6c.
// Copyright (c) 2017, Guillaume Lemaitre. BSD-3-Clause; see NOTICE at the repo root.

/// Reads little-endian numbers and strings out of a byte array at explicit offsets.
///
/// Every value in a PerkinElmer `.sp` file is little-endian. Reading through
/// `littleEndian:` initializers keeps the decoder correct on any host, and the
/// bounds checks turn a truncated or corrupt file into an error instead of a crash.
struct SPByteReader {
    let bytes: [UInt8]

    var count: Int { bytes.count }

    func uint16(at offset: Int) throws(PerkinElmerSPError) -> UInt16 {
        try UInt16(littleEndian: load(at: offset))
    }

    func int16(at offset: Int) throws(PerkinElmerSPError) -> Int16 {
        try Int16(littleEndian: load(at: offset))
    }

    func int32(at offset: Int) throws(PerkinElmerSPError) -> Int32 {
        try Int32(littleEndian: load(at: offset))
    }

    func uint32(at offset: Int) throws(PerkinElmerSPError) -> UInt32 {
        try UInt32(littleEndian: load(at: offset))
    }

    func double(at offset: Int) throws(PerkinElmerSPError) -> Double {
        let bits: UInt64 = try load(at: offset)
        return Double(bitPattern: UInt64(littleEndian: bits))
    }

    func slice(_ offset: Int, length: Int) throws(PerkinElmerSPError) -> ArraySlice<UInt8> {
        try checkBounds(offset, length: length)
        return bytes[offset..<(offset + length)]
    }

    /// Decodes text as UTF-8, falling back to Latin-1 so a file written with a
    /// Windows code page still yields readable metadata rather than an error.
    func string(at offset: Int, length: Int) throws(PerkinElmerSPError) -> String {
        let raw = try slice(offset, length: length)
        if let text = String(validating: raw, as: UTF8.self) { return text }
        return String(raw.map { Character(Unicode.Scalar($0)) })
    }

    private func load<T: FixedWidthInteger>(at offset: Int) throws(PerkinElmerSPError) -> T {
        try checkBounds(offset, length: MemoryLayout<T>.size)
        return bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }

    private func checkBounds(_ offset: Int, length: Int) throws(PerkinElmerSPError) {
        guard offset >= 0, length >= 0, offset <= bytes.count - length else {
            throw .truncated(offset: offset)
        }
    }
}
