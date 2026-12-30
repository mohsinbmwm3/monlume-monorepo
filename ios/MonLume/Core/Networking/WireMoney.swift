import Foundation

/// Wire representation of money: `{"amountMinor": "9413000"}`. A string avoids JSON number precision loss in other clients.
/// Decoding is strict: digits only, optional leading minus, within ±Money.maxInputPaise. A JSON number is rejected.
struct WireMinor: Codable, Equatable {
    let money: Money
    init(_ money: Money) { self.money = money }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard text.range(of: #"^-?[0-9]{1,15}$"#, options: .regularExpression) != nil,
              let v = Int64(text), abs(v) <= Money.maxInputPaise else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid minor-unit amount")
        }
        money = Money(paise: v)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(String(money.paise))
    }
}
