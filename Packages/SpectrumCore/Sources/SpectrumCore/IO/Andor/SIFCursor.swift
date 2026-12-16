/// Reads the text parts of a SIF header: space-separated words, lines and
/// length-prefixed strings, moving forward through the bytes. Every read is
/// bounds checked and throws ``BinaryReader/OutOfBounds`` at the end of the file.
struct SIFCursor {
    let bytes: [UInt8]
    var position: Int

    /// The next word: skips spaces and line ends, then reads up to the next space
    /// or line end (which is consumed).
    mutating func word() throws(BinaryReader.OutOfBounds) -> String {
        while position < bytes.count, bytes[position] == 0x20 || bytes[position] == 0x0A || bytes[position] == 0x0D {
            position += 1
        }
        guard position < bytes.count else { throw BinaryReader.OutOfBounds(offset: position) }
        let start = position
        while position < bytes.count, bytes[position] != 0x20, bytes[position] != 0x0A {
            position += 1
        }
        let word = String(decoding: bytes[start..<position], as: UTF8.self)
        if position < bytes.count { position += 1 }
        return word.trimmingCharacters(in: ["\r"])
    }

    /// The rest of the current line, without its line end, which is consumed.
    mutating func line() throws(BinaryReader.OutOfBounds) -> ArraySlice<UInt8> {
        guard position < bytes.count else { throw BinaryReader.OutOfBounds(offset: position) }
        let start = position
        let end = bytes[start...].firstIndex(of: 0x0A) ?? bytes.count
        position = min(end + 1, bytes.count)
        return bytes[start..<end]
    }

    /// A string stored as its byte count (the rest of the current line) followed
    /// by that many bytes.
    mutating func lengthPrefixed(maximum: Int = 1 << 24) throws(BinaryReader.OutOfBounds) -> ArraySlice<UInt8> {
        let countText = BinaryReader.decodeText(try line())
        guard let count = Int(countText), count >= 0, count <= maximum, count <= bytes.count - position else {
            throw BinaryReader.OutOfBounds(offset: position)
        }
        defer { position += count }
        return bytes[position..<(position + count)]
    }

    /// Moves past spaces and line ends.
    mutating func skipBlanks() {
        while position < bytes.count, bytes[position] == 0x20 || bytes[position] == 0x0A || bytes[position] == 0x0D {
            position += 1
        }
    }
}
