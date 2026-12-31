import Foundation

/// A bank message the user pasted. The text itself is never stored.
struct BankMessage: Identifiable, Hashable {
    enum Kind: String { case cardSpend, cardPayment, cardRefund, accountDebit, accountCredit, statementDue }
    var id: String                    // hash of the text, so the same message is recognised again
    var kind: Kind
    var issuer: Issuer
    var bankName: String?
    var lastFour: String?
    /// nil when the message doesn't say. The user then has to give a date.
    var date: Date?
    var amount: Money                 // for a statement message, the total due
    var title: String
    /// Balance after an account transaction, or what is left of a card's limit.
    var available: Money?
    var minimumDue: Money?
    var dueDate: Date?

    var isCard: Bool { kind != .accountDebit && kind != .accountCredit }
}

/// Reads bank messages the user pastes. Platform-independent on purpose: the same rules can serve a future Android app.
///
/// The wording is invented from the general shape of Indian bank alerts and hasn't been checked against real ones, so everything goes through
/// a preview. Anything that isn't clearly a completed transaction is refused rather than guessed.
enum BankMessageParser {
    enum Refusal: String { case oneTimePassword, notCompleted, notRecognised
        var label: String {
            switch self {
            case .oneTimePassword: "Contains a one-time password, so it was ignored"
            case .notCompleted: "Not a completed transaction"
            case .notRecognised: "Not recognised as a bank transaction"
            }
        }
    }
    enum Outcome { case message(BankMessage), refused(Refusal) }

    private static let money = #"(?:₹|rs\.?|inr)\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)(?![0-9])"#
    private static let otp = Pattern(#"\botp\b|one[ -]?time (password|passcode|pin)|verification code|\bcvv\b|do not share"#)
    /// Announced, asked for or refused, rather than done.
    private static let pending = Pattern(#"\b(will be|to be|would be|shall be)\b.{0,40}\b(debited|credited|charged|deducted)\b|\b(declined|failed|unsuccessful|not processed|insufficient|requested|request from|mandate|pre-?approved|eligible|offer)\b"#)
    private static let amount = Pattern(money)
    private static let spent = Pattern(#"\b(spent|used for|txn of|transaction of|purchase of|charged)\b"#)
    private static let refunded = Pattern(#"\b(refund|refunded|reversed|reversal|cashback)\b"#)
    private static let paid = Pattern(#"\bpayment\b.{0,60}\b(received|credited|successful)\b|\breceived\b.{0,30}\bpayment\b|\bthank you for (your|the) payment\b"#)
    private static let due = Pattern(#"\b(total (amount |amt )?due|total amt due|total dues)\b"#)
    private static let debit = Pattern(#"\b(debited|withdrawn|sent|paid from)\b"#), credit = Pattern(#"\b(credited|deposited|received in)\b"#)
    private static let card = Pattern(#"\b(credit card|card (ending|no|xx)|cardmember|card x)\b|\bcard\b"#), debitCard = Pattern(#"\b(debit|atm) card\b"#)
    private static let account = Pattern(#"\b(a/c|acct?|account)\b"#)
    private static let suffix = Pattern(#"(?:ending(?: with| in)?|card|a/c|acct?|account|no\.?)[^0-9]{0,12}?(?:[x*•]+\s*)?([0-9]{4})(?![0-9,.]*[0-9])|[x*•]{2,}\s*([0-9]{4})(?![0-9])"#)
    private static let available = Pattern(#"\b(?:av(?:ai)?l(?:able)?\.?|total)\s*(?:credit )?(?:lmt|limit|bal(?:ance)?)\b[^0-9₹]{0,12}"# + money)
    private static let minimum = Pattern(#"\bmin(?:imum)?\.?\s*(?:amount |amt |payment )?due\b[^0-9₹]{0,10}"# + money)
    private static let total = Pattern(#"\btotal (?:amount |amt )?dues?\b[^0-9₹]{0,10}"# + money)
    private static let merchant = Pattern(#"\b(?:at|towards|to vpa|to|info:?)\s+([A-Za-z][A-Za-z0-9 &'*_./@\-]{1,60}?)(?=\s+on\b|\s*\.(?:\s|$)|\s*[,;(]|\s+(?:avl|available|ref|upi|if|not)\b|$)"#)
    private static let merchantAfterDate = Pattern(#"\bon\s+[0-9]{1,2}[-/ ][A-Za-z0-9]{2,3}[-/ ][0-9]{2,4}\s+(?:on|at)\s+([A-Za-z][A-Za-z0-9 &'*_/@\-]{1,60}?)(?=\s*\.|\s*,|$)"#)

    /// One message per paragraph.
    static func parse(all text: String) -> [Outcome] {
        String(text.prefix(50_000)).replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n\n")
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }.prefix(100).map(parse)
    }

    static func parse(_ raw: String) -> Outcome {
        let t = StatementText.maskNumbers(raw.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        if otp.matches(t) { return .refused(.oneTimePassword) }
        if pending.matches(t) { return .refused(.notCompleted) }
        let isDebitCard = debitCard.matches(t), isCard = card.matches(t) && !isDebitCard
        let lastFour = suffix.groups(t).map { $0[1].isEmpty ? $0[2] : $0[1] }
        let (issuer, bank) = issuer(t)
        func build(_ k: BankMessage.Kind, _ m: Money, title: String) -> Outcome {
            var out = BankMessage(id: Hashing.sha256Hex(Data(t.utf8)), kind: k, issuer: issuer, bankName: bank, lastFour: lastFour, date: date(t), amount: m, title: title)
            out.available = available.groups(t).flatMap { Money.parse($0[1]) }
            return .message(out)
        }
        // A bill: total due, and usually the minimum and a date.
        if due.matches(t), isCard, let g = total.groups(t), let m = Money.parse(g[1]), m.paise > 0 {
            guard case .message(var b) = build(.statementDue, m, title: "Statement") else { return .refused(.notRecognised) }
            b.minimumDue = minimum.groups(t).flatMap { Money.parse($0[1]) }
            b.dueDate = dates(t).last { $0.label }?.date; b.date = nil; b.available = nil
            return .message(b)
        }
        guard let g = amount.groups(t), let m = Money.parse(g[1]), m.paise > 0 else { return .refused(.notRecognised) }
        let place = (merchantAfterDate.groups(t) ?? merchant.groups(t)).map { LineClassifier.tidy($0[1]) }
        if isCard, !(account.matches(t) && debit.matches(t) && !spent.matches(t)) {
            if refunded.matches(t) { return build(.cardRefund, m, title: place ?? "Refund") }
            if paid.matches(t) { return build(.cardPayment, m, title: "Card payment") }
            if spent.matches(t) { return build(.cardSpend, m, title: place ?? "Card purchase") }
            return .refused(.notRecognised)
        }
        // "debited ... credited to" is one payment out: whichever comes first is about the user's own account.
        guard account.matches(t) || isDebitCard else { return .refused(.notRecognised) }
        func at(_ p: Pattern) -> String.Index? { p.groups(t).flatMap { t.range(of: $0[0])?.lowerBound } }
        switch (at(debit), at(credit)) {
        case (let d?, let c?): return build(d < c ? .accountDebit : .accountCredit, m, title: place ?? (d < c ? "Payment" : "Money received"))
        case (_?, nil): return build(.accountDebit, m, title: place ?? "Payment")
        case (nil, _?): return build(.accountCredit, m, title: place ?? "Money received")
        default: return isDebitCard && spent.matches(t) ? build(.accountDebit, m, title: place ?? "Card purchase") : .refused(.notRecognised)
        }
    }

    /// Every date in the text; `label` is true for one that follows "due".
    private static func dates(_ t: String) -> [(date: Date, label: Bool)] {
        let words = t.split(separator: " ", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "(),;:.")) }
        return words.indices.compactMap { i in
            guard let d = StatementDate.prefix(words[i...].prefix(3).joined(separator: " "))?.date else { return nil }
            return (d, words[max(0, i - 5)..<i].contains { ["due", "by", "before"].contains($0.lowercased()) })
        }
    }
    private static func date(_ t: String) -> Date? { dates(t).first?.date }

    private static func issuer(_ t: String) -> (Issuer, String?) {
        let names: [(String, Issuer, String)] = [("scapia", .scapiaFederal, "Federal Bank"), ("federal bank", .scapiaFederal, "Federal Bank"), ("hsbc", .hsbc, "HSBC"), ("rbl", .rbl, "RBL Bank"),
                                                 ("icici", .iciciAmazonPay, "ICICI Bank"), ("hdfc", .other, "HDFC Bank"), ("sbi", .other, "State Bank of India"), ("axis", .other, "Axis Bank"), ("kotak", .other, "Kotak Mahindra Bank")]
        let l = t.lowercased()
        // The bank that sent it is named first; a payee's bank can follow.
        let hit = names.compactMap { n in l.range(of: "\\b" + n.0, options: .regularExpression).map { ($0.lowerBound, n) } }.min { $0.0 < $1.0 }?.1
        return (hit?.1 ?? .other, hit?.2)
    }
}

/// Adds messages to the data. They fill the gap until the next statement, which then confirms or replaces them.
enum MessagePlanner {
    static let providerID = "message", prefix = "msg-"
    static func isProvisional(_ sourceID: String) -> Bool { sourceID == "manual" || sourceID.hasPrefix(prefix) }

    enum Target: Hashable { case card(String), account(String) }
    enum Status: Equatable { case new, alreadyRecorded, onStatement }

    /// The one card or account the message can be about, or nil if that isn't certain.
    static func target(_ m: BankMessage, in d: FinanceData) -> Target? {
        guard let n = m.lastFour else { return nil }
        if m.isCard {
            // The bank's name may be the co-brand's, so four digits decide when only one card has them.
            let hits = d.cards.filter { c in c.lastFour == n || d.imports.contains { $0.cardID == c.id && $0.lastFour == n } }
            return hits.count == 1 ? .card(hits[0].id) : nil
        }
        let hits = d.bankAccounts.filter { $0.lastFour == n }
        return hits.count == 1 ? .account(hits[0].id) : nil
    }

    static func entryKind(_ k: BankMessage.Kind) -> EntryKind? { switch k { case .cardSpend: .purchase; case .cardPayment: .payment; case .cardRefund: .refund; default: nil } }
    private static func near(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) <= 3.5 * 86_400 }

    static func status(_ m: BankMessage, date: Date, target: Target, in d: FinanceData) -> Status {
        if d.imports.contains(where: { $0.contentSHA256 == m.id }) { return .alreadyRecorded }
        switch target {
        case .card(let id):
            let latest = d.statements.filter { $0.cardID == id }.map(\.periodEnd).max()
            if m.kind == .statementDue { return latest.map { l in m.dueDate.map { $0 <= l || d.statements.contains { $0.cardID == id && $0.dueDate == m.dueDate } } ?? false } == true ? .onStatement : .new }
            // Another message with the same amount is another purchase. The same amount from a statement, or typed by hand, is this one.
            if d.entries.contains(where: { $0.cardID == id && $0.amount == m.amount && $0.kind == entryKind(m.kind) && !$0.sourceID.hasPrefix(prefix) && near($0.date, date) }) { return .alreadyRecorded }
            return latest.map { date <= $0 } == true ? .onStatement : .new
        case .account(let id):
            return d.bankTransactions.contains { $0.accountID == id && $0.amount == m.amount && ($0.direction == .credit) == (m.kind == .accountCredit) && !$0.sourceID.hasPrefix(prefix) && near($0.date, date) } ? .alreadyRecorded : .new
        }
    }

    @discardableResult
    static func apply(_ m: BankMessage, date: Date, target: Target, to d: inout FinanceData, now: Date = Date(), mint: () -> String = { UUID().uuidString }) throws -> ImportRecord {
        guard status(m, date: date, target: target, in: d) == .new else { throw ImportPlanner.Failure.nothingToImport }
        var r = ImportRecord(id: prefix + mint(), importedAt: now, providerID: providerID, issuer: m.issuer, contentSHA256: m.id, lastFour: m.lastFour, statementDate: date)
        switch target {
        case .card(let id):
            guard m.isCard, let i = d.cards.firstIndex(where: { $0.id == id }) else { throw ImportPlanner.Failure.targetMissing }
            r.cardID = id
            let before = d.cards[i]
            if let kind = entryKind(m.kind) {
                let e = LedgerEntry(id: mint(), cardID: id, date: date, title: m.title, amount: m.amount, kind: kind,
                                    category: kind == .purchase ? LineClassifier.spending(m.title) : kind == .payment ? "Transfer" : "Card charges", sourceID: r.id, provenance: .estimated)
                d.entries.insert(e, at: 0); r.entryIDs = [e.id]
                switch kind {
                case .purchase: d.cards[i].postedUnbilled += m.amount
                case .payment: d.cards[i].remainingBilled = max(.zero, before.remainingBilled - m.amount)
                default: d.cards[i].postedUnbilled = max(.zero, before.postedUnbilled - m.amount)
                }
            } else {
                r.totalDue = m.amount; r.minimumDue = m.minimumDue
                d.cards[i].remainingBilled = m.amount; d.cards[i].postedUnbilled = .zero; d.cards[i].dueDate = m.dueDate ?? before.dueDate
            }
            r.billedDelta = d.cards[i].remainingBilled - before.remainingBilled; r.unbilledDelta = d.cards[i].postedUnbilled - before.postedUnbilled; r.previousDueDate = before.dueDate
            if d.cards[i].remainingBilled != before.remainingBilled {
                d.origins[BalanceOrigin.key(card: id)] = BalanceOrigin(kind: m.kind == .statementDue ? .message : .calculated, amount: d.cards[i].remainingBilled, asOf: date, updatedAt: now, sourceID: r.id)
            }
        case .account(let id):
            guard !m.isCard, d.bankAccounts.contains(where: { $0.id == id }) else { throw ImportPlanner.Failure.targetMissing }
            r.accountID = id
            let t = BankTransaction(id: "txn-" + mint(), accountID: id, date: date, title: m.title, amount: m.amount, direction: m.kind == .accountCredit ? .credit : .debit,
                                    category: m.kind == .accountCredit ? "Income or transfer" : LineClassifier.spending(m.title), balanceAfter: m.available, sourceID: r.id, provenance: .estimated)
            d.bankTransactions.append(t); r.transactionIDs = [t.id]
            // The bank's own figure. An older message can't replace a newer balance, because the newest date wins.
            if let a = m.available {
                let b = AccountBalance(id: "bal-" + mint(), accountID: id, asOf: date, amount: a, provenance: .unknown, sourceID: r.id, isAvailable: true)
                d.balances.append(b); r.balanceIDs = [b.id]
            }
        }
        d.imports.append(r)
        return r
    }

    /// Puts a card back as it was, unless a statement has since replaced the figures the message changed.
    static func undoCard(_ r: ImportRecord, in d: inout FinanceData) {
        guard let i = d.cards.firstIndex(where: { $0.id == r.cardID }), let billed = r.billedDelta, let unbilled = r.unbilledDelta,
              !d.imports.contains(where: { $0.cardID == r.cardID && $0.appliedCard != nil && $0.importedAt >= r.importedAt }) else { return }
        d.cards[i].remainingBilled = max(.zero, d.cards[i].remainingBilled - billed); d.cards[i].postedUnbilled = max(.zero, d.cards[i].postedUnbilled - unbilled)
        if r.totalDue != nil { d.cards[i].dueDate = r.previousDueDate }
        d.origins[BalanceOrigin.key(card: d.cards[i].id)] = nil
    }
}
