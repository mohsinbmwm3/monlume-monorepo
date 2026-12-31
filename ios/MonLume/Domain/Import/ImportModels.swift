import Foundation

// Models for imported data. Card statements reuse `Statement`, `StatementLine`, `SourceDocument` and `LedgerEntry`; only what those
// can't express is added here.

/// A bank account whose balance comes from imported statements. Cash the user enters by hand stays in `FinanceData.cash`.
struct BankAccount: Identifiable, Hashable, Codable {
    var id: String
    var institution: String
    var name: String
    var lastFour: String?             // never the full number
    var type: String = "savings"      // savings, current, wallet, other
}

/// A balance on a date. Dated balances are never edited: a newer one supersedes an older one.
struct AccountBalance: Identifiable, Hashable, Codable {
    var id: String
    var accountID: String
    var asOf: Date
    var amount: Money
    var provenance: Provenance
    var sourceID: String
    var isAvailable: Bool = false     // "available" rather than ledger balance
    /// Set when MonLume calculated this balance from the one before it (a payment the user recorded).
    var adjustment: Money? = nil
}

/// A bank transaction. Stays on this device unless the user separately chooses to include it in cloud sync.
struct BankTransaction: Identifiable, Hashable, Codable {
    var id: String
    var accountID: String
    var date: Date
    var title: String
    var amount: Money                 // always positive; `direction` carries the sign
    var direction: LineDirection      // credit = money in
    var category: String
    var balanceAfter: Money?
    var sourceID: String
    var provenance: Provenance
}

enum Issuer: String, Codable, CaseIterable, Identifiable {
    case iciciAmazonPay, scapiaFederal, hsbc, rbl, sbi, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .iciciAmazonPay: "ICICI Amazon Pay"
        case .scapiaFederal: "Scapia Federal Bank"
        case .hsbc: "HSBC"
        case .rbl: "RBL Bank"
        case .sbi: "SBI Card"
        case .other: "Other bank"
        }
    }
}

/// Where a balance came from and how fresh it is. `amount` is what it described: if the balance has changed since, the origin no
/// longer applies and isn't shown.
struct BalanceOrigin: Hashable, Codable {
    enum Kind: String, Codable {
        case manual, imported, message, calculated, provider, synced, demo, unknown
        var label: String {
            switch self {
            case .manual: "Entered by you"
            case .imported: "Imported from a statement"
            case .message: "From a bank message"
            case .calculated: "Calculated by MonLume"
            case .provider: "From your provider"
            case .synced: "Synced from another device"
            case .demo: "Demo data"
            case .unknown: "Source unknown"
            }
        }
        var symbol: String {
            switch self {
            case .manual: "pencil"
            case .imported: "doc.text"
            case .message: "message"
            case .calculated: "function"
            case .provider: "building.columns"
            case .synced: "icloud"
            case .demo: "theatermasks"
            case .unknown: "questionmark.circle"
            }
        }
    }
    var kind: Kind
    var amount: Money
    var asOf: Date?                   // the date the balance is true for
    var updatedAt: Date?              // when it was written here
    var sourceID: String?

    static func key(card id: String) -> String { "card/" + id }
    static let cashKey = "cash"
}

/// What one import did, kept so it can be shown, recognised if imported again, and undone. Stored on this device only.
/// The file itself, its name and its password are never kept.
struct ImportRecord: Identifiable, Hashable, Codable {
    var id: String                    // the SourceDocument id
    var importedAt: Date
    var providerID: String
    var issuer: Issuer
    var contentSHA256: String
    var lastFour: String?
    var cardID: String?
    var accountID: String?
    var statementID: String?
    var statementDate: Date?
    var totalDue: Money?
    var minimumDue: Money?
    var entryIDs: [String] = []
    var transactionIDs: [String] = []
    var balanceIDs: [String] = []
    var issues: [String] = []
    // For undo
    var createdCard = false
    var createdAccount = false
    var setIdentity: Bool? = nil                 // this import told the card its bank and last four digits
    var previousCard: CardAccount?
    var appliedCard: CardAccount?
    var matchedEntries: [LedgerEntry] = []       // as they were before the import confirmed them
    var replacedBalances: [AccountBalance] = []
    var previousCash: Money?
    var appliedCash: Money?
    // Bank messages: what they changed on the card, and what a later statement replaced
    var billedDelta: Money?
    var unbilledDelta: Money?
    var previousDueDate: Date?
    var replacedTransactions: [BankTransaction]?
}

extension FinanceData {
    /// Newest balance of an account.
    func latestBalance(_ accountID: String) -> AccountBalance? {
        balances.filter { $0.accountID == accountID }.max { ($0.asOf, $0.id) < ($1.asOf, $1.id) }
    }
    /// Cash entered by hand plus the newest balance of every bank account.
    var totalCash: Money { cash + bankAccounts.compactMap { latestBalance($0.id)?.amount }.total() }
}

// MARK: Parsed, not yet imported

struct ParsedLine: Identifiable, Hashable {
    var id = UUID().uuidString
    var date: Date
    var title: String
    var amount: Money
    var direction: LineDirection
    var category: StatementCategory
    var sourceRef: String
    var balanceAfter: Money? = nil
    /// "3/12" printed on an EMI line.
    var instalment: Instalment? = nil
    struct Instalment: Hashable { var number: Int, total: Int }
}

struct ParsedCardStatement: Hashable {
    var issuer: Issuer
    var lastFour: String?
    var statementDate: Date?
    var periodStart: Date?
    var dueDate: Date?
    var openingBalance: Money?
    var totalDue: Money?
    var minimumDue: Money?
    var creditLimit: Money?
    var availableLimit: Money? = nil
    var lines: [ParsedLine] = []
    /// Rows that look like transactions but couldn't be read. Never dropped silently.
    var unreadRows: [String] = []
    /// The user typed at least one of the totals.
    var completedByUser = false

    var computedClosing: Money? { openingBalance.map { o in Money(paise: lines.reduce(o.paise) { $0 + ($1.direction == .debit ? $1.amount.paise : -$1.amount.paise) }) } }
    /// Printed total due minus what the lines add up to. nil when the file doesn't print both balances.
    var difference: Money? { if let t = totalDue, let c = computedClosing { t - c } else { nil } }
    /// Enough printed information to store a statement, rather than only its transactions.
    var isComplete: Bool { statementDate != nil && openingBalance != nil && totalDue != nil }
}

struct ParsedBankStatement: Hashable {
    var issuer: Issuer
    var institution: String?
    var lastFour: String?
    var openingBalance: Money?
    var closingBalance: Money?
    var closingDate: Date?
    var lines: [ParsedLine] = []
    var unreadRows: [String] = []
    /// Rows whose printed balance doesn't follow from the row before.
    var balanceBreaks = 0
}

enum ParsedDocument: Hashable {
    case card(ParsedCardStatement)
    case bank(ParsedBankStatement)
    var lineCount: Int { switch self { case .card(let c): c.lines.count; case .bank(let b): b.lines.count } }
}
