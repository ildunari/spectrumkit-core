import Foundation

/// Decodes the lines of a JCAMP-DX `(X++(Y..Y))` table.
///
/// Each line starts with an x value and continues with y values written in one of
/// the ASCII compression forms of JCAMP-DX 4.24 (McDonald and Wilks 1988, section 5):
///
/// - AFFN: ordinary numbers separated by spaces, commas or semicolons
///   (`649.8934 9478 9476`, `1.5E-03`).
/// - PAC: numbers separated only by their sign (`7498+725754649+724769841`).
/// - SQZ: the sign and first digit folded into one letter. `@` is 0, `A`–`I` are
///   +1 to +9 and `a`–`i` are −1 to −9, so `B27` is +227 and `j5` would be a DIF.
/// - DIF: like SQZ, but the value is a difference from the previous y. `%` is 0,
///   `J`–`R` are +1 to +9 and `j`–`r` are −1 to −9.
/// - DUP: repeats the previous token. `S`–`Z` are 1 to 8 and `s` is 9, so `T` means
///   "this value twice in all" and `S0` ten times. Repeating a DIF repeats the step.
///
/// When a line ends on a DIF value, the next line repeats that last y as its first
/// y (the "y check value"). The decoder compares the two and drops the repeat.
struct ASDFDecoder {
    /// One decoded line: its leading x as written (before XFACTOR) and its y values
    /// (before YFACTOR), with any y check value already removed. When
    /// `startsWithCheckValue` is true, `x` belongs to the dropped check value, which
    /// is the previous line's last point.
    struct Line: Equatable {
        let x: Double
        let y: [Double]
        let startsWithCheckValue: Bool
    }

    enum Failure: Error, Equatable {
        case invalidCharacter(Character)
        case invalidNumber(String)
        /// A DIF or DUP token with no earlier value to apply it to.
        case danglingDifference
        /// The first y of a line disagrees with the last y of the line before.
        case checkValueMismatch(expected: Double, found: Double)
        /// `?` marks a missing value, which a spectrum cannot hold.
        case missingValue
        case missingX
        /// More values than ``maximumCount``, for example from a huge DUP count in a
        /// damaged file. Stops decoding before memory runs out.
        case tooManyValues
    }

    /// The most y values the decoder will produce in total.
    let maximumCount: Int
    private(set) var lines: [Line] = []
    private var count = 0
    private var lastY: Double?
    private var previousLineEndedInDifference = false

    init(maximumCount: Int = 10_000_000) {
        self.maximumCount = maximumCount
    }

    /// Decodes one data line and appends it to ``lines``. Blank lines are ignored.
    mutating func append(line text: Substring) throws(Failure) {
        let tokens = try Self.tokens(in: text)
        guard let first = tokens.first else { return }
        guard case let .absolute(x) = first else { throw .missingX }

        var values: [Double] = []
        var previous: Token?
        var previousValue = lastY
        var endedInDifference = false
        // Every line opens its y values with an absolute value (the check value in
        // DIF form), so a DIF or DUP may not reach back into the line before.
        var hasAbsolute = false
        for token in tokens.dropFirst() {
            // One extra value is allowed for a check value that is dropped below.
            guard count + values.count <= maximumCount else { throw .tooManyValues }
            switch token {
            case let .absolute(value):
                values.append(value)
                previousValue = value
                endedInDifference = false
                hasAbsolute = true
            case let .difference(step):
                guard hasAbsolute, let base = previousValue else { throw .danglingDifference }
                let value = base + step
                values.append(value)
                previousValue = value
                endedInDifference = true
            case let .duplicate(repeats):
                guard let repeated = previous, let base = previousValue, repeats >= 1 else {
                    throw .danglingDifference
                }
                // Checked before the loop, so a DUP of a billion stops at once.
                guard repeats - 1 <= maximumCount + 1 - count - values.count else { throw .tooManyValues }
                var value = base
                for _ in 1..<repeats {
                    if case let .difference(step) = repeated { value += step }
                    values.append(value)
                }
                previousValue = value
            }
            if case .duplicate = token {} else { previous = token }
        }

        // The y check value: in DIF form a line repeats the previous line's last y.
        let hasCheckValue = previousLineEndedInDifference && lastY != nil && !values.isEmpty
        if hasCheckValue, let expected = lastY, let firstY = values.first {
            let tolerance = max(1e-9, abs(expected) * 1e-9)
            guard abs(firstY - expected) <= tolerance else {
                throw .checkValueMismatch(expected: expected, found: firstY)
            }
            values.removeFirst()
        }

        guard count + values.count <= maximumCount else { throw .tooManyValues }
        count += values.count
        lines.append(Line(x: x, y: values, startsWithCheckValue: hasCheckValue))
        lastY = previousValue
        // A line holding only its check value ends on an absolute value, so the next
        // line (if any) has no check value of its own.
        previousLineEndedInDifference = endedInDifference
    }

    // MARK: - Tokens

    enum Token: Equatable {
        case absolute(Double)
        case difference(Double)
        case duplicate(Int)
    }

    private enum Kind { case absolute, difference, duplicate }

    static func tokens(in text: Substring) throws(Failure) -> [Token] {
        var tokens: [Token] = []
        var kind: Kind?
        var digits = ""
        var isCompressed = false

        func flush() throws(Failure) {
            guard let current = kind else { return }
            defer { kind = nil; digits = ""; isCompressed = false }
            switch current {
            case .absolute:
                guard let value = Double(digits), value.isFinite else { throw .invalidNumber(digits) }
                tokens.append(.absolute(value))
            case .difference:
                guard let value = Double(digits), value.isFinite else { throw .invalidNumber(digits) }
                tokens.append(.difference(value))
            case .duplicate:
                guard let value = Int(digits) else { throw .invalidNumber(digits) }
                tokens.append(.duplicate(value))
            }
        }

        let characters = Array(text)
        // A line of plain numbers (separated internally by whitespace, commas or semicolons,
        // with no SQZ, DIF or DUP letters other than E) is AFFN, so an E inside a y value
        // there is an exponent, even in 1 1E3. Requiring an internal delimiter keeps packed
        // lines (even with leading or trailing whitespace) whose only SQZ letters happen to
        // be E/e (such as "100E23E45" or " 1+523E45 ") from being read as AFFN, and the
        // leading x is excluded because in 1E3 the E is SQZ +53.
        let isDelimiter: (Character) -> Bool = { $0 == " " || $0 == "\t" || $0 == "," || $0 == ";" }
        let firstNonSpace = characters.firstIndex { $0 != " " && $0 != "\t" }
        let lastNonSpace = characters.lastIndex { $0 != " " && $0 != "\t" }
        let hasInternalDelimiter: Bool
        if let firstNonSpace, let lastNonSpace, firstNonSpace < lastNonSpace {
            hasInternalDelimiter = characters[firstNonSpace...lastNonSpace].contains(where: isDelimiter)
        } else {
            hasInternalDelimiter = false
        }
        let isPlainNumbers = hasInternalDelimiter && characters.allSatisfy { character in
            character.isASCII && (character.isNumber || " \t,;.+-Ee".contains(character))
        }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            defer { index += 1 }

            if character.isNumber && character.isASCII || character == "." {
                if kind == nil { kind = .absolute; isCompressed = false }
                digits.append(character)
                continue
            }
            // An exponent inside an AFFN number, such as 1.5E-03, 1.5E3 or 1E3.
            // Compressed SQZ tokens never carry scientific exponents, and a SQZ E or e
            // is never directly followed by a sign.
            if character == "E" || character == "e", kind == .absolute, !isCompressed, index + 1 < characters.count {
                let next = characters[index + 1]
                if next == "+" || next == "-" {
                    digits.append("E")
                    digits.append(next)
                    index += 1
                    continue
                }
                // The leading x never takes a signless exponent: in 599.860E3 the E is
                // the SQZ y value 53 that replaced the separator after the x.
                if !tokens.isEmpty, digits.contains(".") || isPlainNumbers, next.isASCII, next.isNumber {
                    digits.append("E")
                    continue
                }
            }
            if character == " " || character == "\t" || character == "," || character == ";" {
                try flush()
                continue
            }
            if character == "+" || character == "-" {
                try flush()
                kind = .absolute
                isCompressed = false
                digits = character == "-" ? "-" : ""
                continue
            }
            if character == "?" { throw .missingValue }
            guard let (newKind, prefix) = compressed(character) else {
                throw .invalidCharacter(character)
            }
            try flush()
            kind = newKind
            isCompressed = true
            digits = prefix
        }
        try flush()
        return tokens
    }

    /// The token kind and leading digits (with sign) a SQZ, DIF or DUP letter stands for.
    private static func compressed(_ character: Character) -> (Kind, String)? {
        guard let ascii = character.asciiValue else { return nil }
        switch ascii {
        case UInt8(ascii: "@"): return (.absolute, "0")
        case UInt8(ascii: "A")...UInt8(ascii: "I"): return (.absolute, "\(ascii - UInt8(ascii: "A") + 1)")
        case UInt8(ascii: "a")...UInt8(ascii: "i"): return (.absolute, "-\(ascii - UInt8(ascii: "a") + 1)")
        case UInt8(ascii: "%"): return (.difference, "0")
        case UInt8(ascii: "J")...UInt8(ascii: "R"): return (.difference, "\(ascii - UInt8(ascii: "J") + 1)")
        case UInt8(ascii: "j")...UInt8(ascii: "r"): return (.difference, "-\(ascii - UInt8(ascii: "j") + 1)")
        case UInt8(ascii: "S")...UInt8(ascii: "Z"): return (.duplicate, "\(ascii - UInt8(ascii: "S") + 1)")
        case UInt8(ascii: "s"): return (.duplicate, "9")
        default: return nil
        }
    }
}
