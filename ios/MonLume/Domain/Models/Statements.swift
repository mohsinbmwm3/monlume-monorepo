import Foundation

// Statement-level models. Mirrors contracts/API_CONTRACT.md. Original printed data is stored as received and never overwritten;
// anything MonLume computes lives beside it, never in place of it.

enum LineDirection: String, Codable { case debit, credit }

enum ChargeGroup: String, Codable, CaseIterable, Identifiable {
    case interest, fees, taxes, reversals
    var id: String { rawValue }
    var label: String {
        switch self { case .interest: "Interest"; case .fees: "Fees"; case .taxes: "Taxes"; case .reversals: "Reversals" }
    }
}

enum StatementCategory: String, Codable, CaseIterable, Identifiable {
    case purchase, payment, refund
    case financeInterest, lateFee, emiProcessingFee, annualFee, forexMarkup, otherFee, gst, reversal
    case emiConversion, emiInstalment, adjustment
    var id: String { rawValue }

    var label: String {
        switch self {
        case .purchase: "Purchases"
        case .payment: "Payments"
        case .refund: "Refunds"
        case .financeInterest: "Finance interest"
        case .lateFee: "Late fees"
        case .emiProcessingFee: "EMI processing fees"
        case .annualFee: "Annual fees"
        case .forexMarkup: "Forex markup"
        case .otherFee: "Other fees"
        case .gst: "GST and taxes"
        case .reversal: "Reversals"
        case .emiConversion: "EMI conversions"
        case .emiInstalment: "EMI instalments"
        case .adjustment: "Adjustments"
        }
    }
    var symbol: String {
        switch self {
        case .purchase: "bag"
        case .payment: "arrow.left.arrow.right"
        case .refund: "arrow.uturn.left.circle"
        case .financeInterest: "percent"
        case .lateFee, .emiProcessingFee, .annualFee, .forexMarkup, .otherFee: "square.stack.3d.up"
        case .gst: "doc.text"
        case .reversal: "arrow.uturn.backward"
        case .emiConversion: "arrow.triangle.2.circlepath"
        case .emiInstalment: "calendar.badge.clock"
        case .adjustment: "slider.horizontal.3"
        }
    }
    /// Cost-of-credit group; nil for lines that are not a cost of credit.
    var chargeGroup: ChargeGroup? {
        switch self {
        case .financeInterest: .interest
        case .lateFee, .emiProcessingFee, .annualFee, .forexMarkup, .otherFee: .fees
        case .gst: .taxes
        case .reversal: .reversals
        default: nil
        }
    }
    var isCharge: Bool { chargeGroup != nil }
}

struct StatementLine: Identifiable, Hashable, Codable {
    var id: String
    var statementID: String
    var cardID: String
    var date: Date
    var title: String
    var amount: Money                 // always positive; `direction` carries the sign
    var direction: LineDirection
    var category: StatementCategory
    var provenance: Provenance
    var sourceRef: String             // page and line in the source document
    var linkedLineID: String?         // reversal → fee; EMI conversion → purchase

    /// Two lines are the same transaction only if this key matches AND they come from different statements.
    var dedupeKey: String {
        let day = Reconciliation.calendar.dateComponents([.year, .month, .day], from: date)
        let t = title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "\(cardID)|\(day.year!)-\(day.month!)-\(day.day!)|\(amount.paise)|\(category.rawValue)|\(t)"
    }
    /// Signed effect on the statement balance: debits increase, credits decrease.
    var signedPaise: Int64 { direction == .debit ? amount.paise : -amount.paise }
}

struct Statement: Identifiable, Hashable, Codable {
    var id: String
    var cardID: String
    var periodStart: Date
    var periodEnd: Date               // statement date
    var dueDate: Date?
    var openingBalance: Money         // as printed
    var printedClosingBalance: Money  // as printed
    var sourceID: String
    var provenance: Provenance
    var lines: [StatementLine]
    // As printed on the statement date. nil = not printed or not read, never zero.
    var minimumDue: Money? = nil
    var creditLimit: Money? = nil
    var availableLimit: Money? = nil

    var monthIndex: Int {
        let c = Reconciliation.calendar.dateComponents([.year, .month], from: periodEnd)
        return c.year! * 12 + c.month!
    }
}
