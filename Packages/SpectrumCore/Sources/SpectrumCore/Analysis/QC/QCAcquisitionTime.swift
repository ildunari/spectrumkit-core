import Foundation

/// When a check-standard spectrum was acquired, as a wall-clock date and time with
/// no time zone. Only the run order matters for the trend, and vendor files record
/// local instrument time without a zone, so none is assumed or converted.
///
/// Parsed only from unambiguous ISO-style text: `2026-10-17`, `2026-10-17 09:30`,
/// `2026-10-17T09:30:15` (a trailing `Z` is accepted and ignored). Day-first or
/// month-first text such as `10/03/2026` is ambiguous across vendors and locales,
/// so it is not guessed: the time stays unknown and order-dependent checks are
/// not assessed.
public struct QCAcquisitionTime: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let year: Int, month: Int, day: Int
    public let hour: Int, minute: Int, second: Int

    public init?(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) {
        guard (1...9999).contains(year), (1...12).contains(month), (1...Self.days(in: month, year: year)).contains(day),
              (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second) else { return nil }
        (self.year, self.month, self.day, self.hour, self.minute, self.second) = (year, month, day, hour, minute, second)
    }

    /// Reads ISO-style text, or nil when it is not in one of the accepted forms.
    public init?(parsing raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("Z") { text.removeLast() }
        let halves = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "T" || $0 == " " })
        guard halves.count == 1 || halves.count == 2 else { return nil }
        let date = halves[0].split(separator: "-", omittingEmptySubsequences: false)
        guard date.count == 3, date[0].count == 4, date[1].count == 2, date[2].count == 2,
              let y = Int(date[0]), let m = Int(date[1]), let d = Int(date[2]) else { return nil }
        var clock = [0, 0, 0]
        if halves.count == 2 {
            let parts = halves[1].split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 || parts.count == 3 else { return nil }
            for (i, part) in parts.enumerated() {
                // Fractional seconds are dropped; they cannot change a run order that matters here.
                let whole = i == 2 ? part.split(separator: ".").first ?? part : part
                guard whole.count == 2, let value = Int(whole) else { return nil }
                clock[i] = value
            }
        }
        self.init(year: y, month: m, day: d, hour: clock[0], minute: clock[1], second: clock[2])
    }

    public var description: String {
        String(format: "%04d-%02d-%02dT%02d:%02d:%02d", year, month, day, hour, minute, second)
    }

    public static func < (a: Self, b: Self) -> Bool {
        (a.year, a.month, a.day, a.hour, a.minute, a.second) < (b.year, b.month, b.day, b.hour, b.minute, b.second)
    }

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let value = Self(parsing: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO date and time: \(text)"))
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }

    private static func days(in month: Int, year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }
}

/// Where a run's acquisition time came from.
public enum QCDateSource: String, Sendable, Hashable, Codable {
    /// Given by the user (a dates CSV, or the caller).
    case declared
    /// Read from the file's `date` (and `time`) metadata.
    case metadata
    /// Not known: the file had no date, or one in a form that is not read.
    case unknown
}

extension QCAcquisitionTime {
    /// The acquisition time in imported metadata: `date`, combined with `time` when
    /// the date has none, else the `acquired` timestamp some readers (OMNIC, SIF)
    /// store. Keys match in any case (JCAMP-DX keeps `DATE` and `TIME` as written).
    /// nil when absent or not ISO-style (see the type's notes).
    public static func fromMetadata(_ original: [String: String]) -> QCAcquisitionTime? {
        var metadata: [String: String] = [:]
        for key in original.keys.sorted() where metadata[key.lowercased()] == nil || key == key.lowercased() {
            metadata[key.lowercased()] = original[key]
        }
        guard let date = metadata["date"]?.trimmingCharacters(in: .whitespaces), !date.isEmpty else {
            guard let acquired = metadata["acquired"]?.trimmingCharacters(in: .whitespaces), !acquired.isEmpty else { return nil }
            return QCAcquisitionTime(parsing: acquired)
        }
        if let time = metadata["time"]?.trimmingCharacters(in: .whitespaces), !time.isEmpty,
           !date.contains(":"), let combined = QCAcquisitionTime(parsing: date + "T" + time) {
            return combined
        }
        return QCAcquisitionTime(parsing: date)
    }
}
