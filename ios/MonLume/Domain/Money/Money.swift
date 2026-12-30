import Foundation

/// Money stored as integer paise (minor units). Never persists binary Double money.
struct Money: Hashable, Codable, Comparable {
    var paise: Int64
    init(paise: Int64) { self.paise = paise }

    static let zero = Money(paise: 0)
    static func rupees(_ r: Int64) -> Money { Money(paise: r * 100) }
    /// Largest magnitude accepted from user input or computation: 10^14 paise (₹10^12, one lakh crore). Keeps any sum of
    /// realistic values far from Int64 overflow (~9.2 × 10^18).
    static let maxInputPaise: Int64 = 100_000_000_000_000
    static var maxInput: Money { Money(paise: maxInputPaise) }

    /// Rounds to the nearest paisa. Non-finite input becomes zero; out-of-range input is clamped to ±maxInput.
    /// Never traps (Int64(Double) traps on NaN, infinity and overflow). Use only at domain output boundaries.
    static func fromDouble(_ rupees: Double) -> Money {
        guard rupees.isFinite else { return .zero }
        let paise = (rupees * 100).rounded()
        if paise >= Double(maxInputPaise) { return Money(paise: maxInputPaise) }
        if paise <= -Double(maxInputPaise) { return Money(paise: -maxInputPaise) }
        return Money(paise: Int64(paise))
    }

    /// Exact parse of user text such as "1,25,000.50" or "₹ 4200". Accepts an optional sign, digits and at most two
    /// decimal places. Rejects empty, malformed or trailing-garbage input and values beyond ±maxInput.
    /// No floating point involved.
    static func parse(_ text: String) -> Money? {
        let cleaned = text.filter { !$0.isWhitespace && $0 != "," && $0 != "₹" }
        guard cleaned.range(of: #"^-?[0-9]+(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
              let d = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let n = NSDecimalNumber(decimal: d * 100)
        guard n.compare(NSDecimalNumber(value: maxInputPaise)) != .orderedDescending,
              n.compare(NSDecimalNumber(value: -maxInputPaise)) != .orderedAscending else { return nil }
        return Money(paise: n.int64Value)
    }

    /// Overflow-checked arithmetic for code that handles untrusted or imported values.
    func adding(_ other: Money) -> Money? {
        let (v, overflow) = paise.addingReportingOverflow(other.paise)
        return overflow ? nil : Money(paise: v)
    }
    func subtracting(_ other: Money) -> Money? {
        let (v, overflow) = paise.subtractingReportingOverflow(other.paise)
        return overflow ? nil : Money(paise: v)
    }

    var rupees: Double { Double(paise) / 100 }
    var isNegative: Bool { paise < 0 }

    static func < (a: Money, b: Money) -> Bool { a.paise < b.paise }
    static func + (a: Money, b: Money) -> Money { Money(paise: a.paise + b.paise) }
    static func - (a: Money, b: Money) -> Money { Money(paise: a.paise - b.paise) }
    static prefix func - (a: Money) -> Money { Money(paise: -a.paise) }
    static func += (a: inout Money, b: Money) { a.paise += b.paise }
    static func -= (a: inout Money, b: Money) { a.paise -= b.paise }
}

extension Sequence where Element == Money {
    func total() -> Money { reduce(.zero, +) }
}

/// Display style for amounts. Lives in the domain so the data layer needn't depend on view types.
enum MoneyStyle { case full, abbreviated }

enum MoneyFormat {
    private static let full: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_IN")
        f.numberStyle = .currency
        f.currencyCode = "INR"
        f.currencySymbol = "₹"
        f.maximumFractionDigits = 0
        return f
    }()

    /// Full figure with Indian digit grouping, e.g. ₹2,85,000.
    static func fullString(_ m: Money) -> String {
        let whole = Double(m.paise) / 100
        return full.string(from: NSNumber(value: whole.rounded())) ?? "₹\(Int(whole))"
    }

    /// Summary figure, e.g. ₹2.85L or ₹1.19Cr. Under ₹1 lakh falls back to full.
    static func abbreviatedString(_ m: Money) -> String {
        let value = abs(m.rupees)
        let sign = m.isNegative ? "-" : ""
        func trim(_ d: Double) -> String {
            var s = String(format: "%.2f", d)
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
            return s
        }
        if value >= 10_000_000 { return "\(sign)₹\(trim(value / 10_000_000))Cr" }
        if value >= 100_000 { return "\(sign)₹\(trim(value / 100_000))L" }
        return fullString(m)
    }

    static func percent(_ v: Double, digits: Int = 2) -> String {
        String(format: "%.\(digits)f%%", v)
    }
}
