import Foundation

// A ZIP container for the spreadsheet export (an .xlsx file is a ZIP of XML parts).
// Foundation has no ZIP writer on Linux and deflate is not reliably available there,
// so entries are stored uncompressed (method 0), which every ZIP reader accepts.
// Layout from PKWARE's APPNOTE.TXT 6.3.10: a local file header and the bytes for each
// entry (4.3.7), then the central directory (4.3.12) and its end record (4.3.16).
// Written from the specification; no ZIP library's code was used.

/// Writes and reads ZIP archives of stored (uncompressed) entries.
public enum ZipArchive {
    /// One file in the archive. `path` uses "/" between folders.
    public struct Entry: Sendable, Hashable {
        public var path: String
        public var data: Data

        public init(path: String, data: Data) {
            self.path = path
            self.data = data
        }
    }

    public enum Error: Swift.Error, Equatable {
        /// The bytes are not a ZIP archive this reader understands.
        case malformed(String)
        /// An entry is compressed; only stored entries are read.
        case unsupportedMethod(UInt16)
        /// An entry's bytes do not match its CRC-32.
        case checksumMismatch(String)
        /// More than 65 535 entries, or an entry or archive over 4 GiB (ZIP64 is not written).
        case tooLarge
    }

    /// Every entry gets the same time stamp, 1980-01-01 00:00 (the earliest MS-DOS
    /// date), so exporting the same data twice gives identical bytes.
    static let dosTime: UInt16 = 0
    static let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1

    /// The archive's bytes, entries in the given order.
    public static func archive(_ entries: [Entry]) throws -> Data {
        var writer = Writer()
        for entry in entries { try writer.append(entry) }
        return try writer.finish()
    }

    /// Incremental ZIP assembly: callers can discard each part after appending it.
    /// The final archive and small central directory are the only retained buffers.
    struct Writer {
        private var out = Data()
        private var central = Data()
        private var count = 0

        mutating func append(_ entry: Entry) throws {
            let name = Data(entry.path.utf8)
            guard entry.data.count < Int(UInt32.max), out.count < Int(UInt32.max), name.count <= Int(UInt16.max) else { throw Error.tooLarge }
            try Task.checkCancellation()
            // Reject ZIP32 overflow before growing the archive, including its
            // central record and end marker, instead of after the large copy.
            let growth = 30 + name.count + entry.data.count + 46 + name.count + 22
            guard growth < Int(UInt32.max) - out.count - central.count, count < Int(UInt16.max) else { throw Error.tooLarge }
            let crc = try CRC32.checkedChecksum(entry.data)
            let offset = UInt32(out.count)
            let size = UInt32(entry.data.count)
            // Bit 11: the name is UTF-8.
            let flags: UInt16 = 0x0800

            out.appendLE(UInt32(0x0403_4B50))
            out.appendLE(UInt16(20))            // version needed: 2.0
            out.appendLE(flags)
            out.appendLE(UInt16(0))             // method: stored
            out.appendLE(dosTime)
            out.appendLE(dosDate)
            out.appendLE(crc)
            out.appendLE(size)                  // compressed size
            out.appendLE(size)                  // uncompressed size
            out.appendLE(UInt16(name.count))
            out.appendLE(UInt16(0))             // extra field length
            out.append(name)
            out.append(entry.data)

            central.appendLE(UInt32(0x0201_4B50))
            central.appendLE(UInt16(20))        // made by: 2.0, MS-DOS attributes
            central.appendLE(UInt16(20))
            central.appendLE(flags)
            central.appendLE(UInt16(0))
            central.appendLE(dosTime)
            central.appendLE(dosDate)
            central.appendLE(crc)
            central.appendLE(size)
            central.appendLE(size)
            central.appendLE(UInt16(name.count))
            central.appendLE(UInt16(0))         // extra
            central.appendLE(UInt16(0))         // comment
            central.appendLE(UInt16(0))         // disk number
            central.appendLE(UInt16(0))         // internal attributes
            central.appendLE(UInt32(0))         // external attributes
            central.appendLE(offset)
            central.append(name)
            count += 1
        }

        mutating func finish() throws -> Data {
            guard out.count + central.count < Int(UInt32.max) else { throw Error.tooLarge }
            let centralOffset = UInt32(out.count)
            out.append(central)
            out.appendLE(UInt32(0x0605_4B50))
            out.appendLE(UInt16(0))                 // this disk
            out.appendLE(UInt16(0))                 // disk with the central directory
            out.appendLE(UInt16(count))
            out.appendLE(UInt16(count))
            out.appendLE(UInt32(central.count))
            out.appendLE(centralOffset)
            out.appendLE(UInt16(0))                 // comment length
            return out
        }
    }

    /// Reads a stored-entry archive through its central directory, checking each
    /// entry's CRC-32 and that its local header agrees with the directory. Used to
    /// test the writer; not a general ZIP reader (no deflate, no ZIP64).
    public static func entries(in data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw Error.malformed("too short") }
        // The end record is the last 22 bytes when there is no archive comment.
        var end = bytes.count - 22
        while end >= 0, bytes.readLE32(at: end) != 0x0605_4B50 { end -= 1 }
        guard end >= 0 else { throw Error.malformed("no end of central directory") }
        let count = Int(bytes.readLE16(at: end + 10))
        let centralOffset = Int(bytes.readLE32(at: end + 16))
        var position = centralOffset
        var entries: [Entry] = []
        for _ in 0..<count {
            guard position + 46 <= bytes.count, bytes.readLE32(at: position) == 0x0201_4B50 else {
                throw Error.malformed("bad central directory header")
            }
            let method = bytes.readLE16(at: position + 10)
            let crc = bytes.readLE32(at: position + 16)
            let size = Int(bytes.readLE32(at: position + 20))
            let nameLength = Int(bytes.readLE16(at: position + 28))
            let extraLength = Int(bytes.readLE16(at: position + 30))
            let commentLength = Int(bytes.readLE16(at: position + 32))
            let local = Int(bytes.readLE32(at: position + 42))
            guard position + 46 + nameLength <= bytes.count else { throw Error.malformed("name runs past the end") }
            let name = String(decoding: bytes[(position + 46)..<(position + 46 + nameLength)], as: UTF8.self)
            guard method == 0 else { throw Error.unsupportedMethod(method) }

            guard local + 30 <= bytes.count, bytes.readLE32(at: local) == 0x0403_4B50,
                  bytes.readLE32(at: local + 14) == crc, Int(bytes.readLE32(at: local + 22)) == size else {
                throw Error.malformed("local header for \(name) does not match the directory")
            }
            let start = local + 30 + Int(bytes.readLE16(at: local + 26)) + Int(bytes.readLE16(at: local + 28))
            guard start + size <= bytes.count else { throw Error.malformed("\(name) runs past the end") }
            let contents = Data(bytes[start..<(start + size)])
            guard CRC32.checksum(contents) == crc else { throw Error.checksumMismatch(name) }
            entries.append(Entry(path: name, data: contents))
            position += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }
}

/// CRC-32 as ZIP uses it (ISO 3309 / ITU-T V.42: reflected polynomial 0xEDB88320,
/// initial value and final XOR 0xFFFFFFFF). The check value of "123456789" is 0xCBF43926.
public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }

    public static func checksum(_ data: Data) -> UInt32 {
        checksum(data, checking: {})
    }

    static func checkedChecksum(_ data: Data) throws -> UInt32 {
        try checksum(data, checking: { try Task.checkCancellation() })
    }

    private static func checksum(_ data: Data, checking check: () throws -> Void) rethrows -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for (index, byte) in data.enumerated() {
            if index % 65_536 == 0 { try check() }
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

}

extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    mutating func appendLE(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { append(UInt8((value >> UInt32(shift)) & 0xFF)) }
    }
}

private extension [UInt8] {
    func readLE16(at index: Int) -> UInt16 {
        guard index + 2 <= count else { return 0 }
        return UInt16(self[index]) | UInt16(self[index + 1]) << 8
    }

    func readLE32(at index: Int) -> UInt32 {
        guard index + 4 <= count else { return 0 }
        return UInt32(self[index]) | UInt32(self[index + 1]) << 8 | UInt32(self[index + 2]) << 16 | UInt32(self[index + 3]) << 24
    }
}
