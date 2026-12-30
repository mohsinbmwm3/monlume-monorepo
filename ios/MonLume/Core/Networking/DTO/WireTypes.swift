import Foundation

/// A signed integer amount of minor currency units (paise) sent as a base-10 JSON string, for example `"9413000"`.
/// Strings stay exact above 2^53 in every client. Decoding is strict and matches the backend's schema pattern
/// `^-?(0|[1-9][0-9]{0,13}|100000000000000)$`: no decimal point, exponent, plus sign, leading zero, space or locale
/// separator, and nothing beyond ±Money.maxInputPaise. A JSON number is rejected. No floating point is involved.
struct MinorString: Codable, Equatable, Hashable {
    let value: Int64
    var money: Money { Money(paise: value) }

    init(_ value: Int64) { self.value = value }
    init(_ money: Money) { self.value = money.paise }

    static let pattern = #"^-?(0|[1-9][0-9]{0,13}|100000000000000)$"#

    static func parse(_ text: String) -> Int64? {
        guard text.range(of: pattern, options: .regularExpression) != nil, let v = Int64(text), abs(v) <= Money.maxInputPaise else { return nil }
        return v
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard let v = Self.parse(text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid minor-unit amount")
        }
        value = v
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        guard abs(value) <= Money.maxInputPaise else {
            throw EncodingError.invalidValue(value, EncodingError.Context(codingPath: encoder.codingPath, debugDescription: "Amount out of range"))
        }
        try c.encode(String(value))
    }
}

/// Ratios in basis points. The backend sends them as strings (`"3817"`); a JSON integer is accepted too. For display only.
struct BpsValue: Codable, Equatable, Hashable {
    let value: Int
    init(_ value: Int) { self.value = value }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { value = i; return }
        let text = try c.decode(String.self)
        guard text.range(of: #"^-?[0-9]{1,9}$"#, options: .regularExpression) != nil, let v = Int(text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid basis-point value")
        }
        value = v
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(String(value))
    }
}

/// A UTC timestamp as sent by the server (with or without fractional seconds). The original text is kept so a
/// decode-then-encode round trip is exact.
struct APITimestamp: Codable, Equatable, Hashable {
    let raw: String
    let date: Date

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard let d = Self.parse(text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid timestamp")
        }
        raw = text; date = d
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }

    /// Whole milliseconds since 1970, the precision this app writes. Used to compare instants regardless of their text form.
    static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    /// For records the app creates. Built from integer milliseconds so writing, reading and rewriting an instant is stable.
    init(date: Date) {
        let ms = Self.milliseconds(date)
        let fraction = ((ms % 1000) + 1000) % 1000, seconds = (ms - fraction) / 1000
        let plain = ISO8601DateFormatter(); plain.formatOptions = [.withInternetDateTime]
        raw = String(plain.string(from: Date(timeIntervalSince1970: TimeInterval(seconds))).dropLast()) + String(format: ".%03dZ", Int(fraction))
        self.date = Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    static func parse(_ text: String) -> Date? {
        guard text.hasSuffix("Z") else { return nil }
        let withFraction = ISO8601DateFormatter(); withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: text) { return d }
        let plain = ISO8601DateFormatter(); plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}

/// A calendar date (`YYYY-MM-DD`) in India Standard Time, the contract's reporting zone. Validated: 2026-02-30 is rejected.
struct APIDate: Codable, Equatable, Hashable, Comparable {
    let year: Int, month: Int, day: Int

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return c
    }()

    init?(year: Int, month: Int, day: Int) {
        guard (1970...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        var comps = DateComponents(); comps.year = year; comps.month = month; comps.day = day; comps.hour = 12
        guard let d = Self.calendar.date(from: comps) else { return nil }
        let back = Self.calendar.dateComponents([.year, .month, .day], from: d)
        guard back.year == year, back.month == month, back.day == day else { return nil }   // rejects rollovers such as Feb 30
        self.year = year; self.month = month; self.day = day
    }

    init?(_ text: String) {
        guard text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        let p = text.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        self.init(year: p[0], month: p[1], day: p[2])
    }

    init(date: Date) {
        let c = Self.calendar.dateComponents([.year, .month, .day], from: date)
        self.year = c.year ?? 1970; self.month = c.month ?? 1; self.day = c.day ?? 1
    }

    var string: String { String(format: "%04d-%02d-%02d", year, month, day) }
    /// Noon IST on that day: stable under any device time zone.
    var date: Date {
        var comps = DateComponents(); comps.year = year; comps.month = month; comps.day = day; comps.hour = 12
        return Self.calendar.date(from: comps) ?? Date(timeIntervalSince1970: 0)
    }

    static func < (a: APIDate, b: APIDate) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        guard let d = APIDate(try c.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid date")
        }
        self = d
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(string)
    }
}

/// Identifier rule from the backend schema.
enum OpaqueID {
    static func isValid(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$"#, options: .regularExpression) != nil }
}
