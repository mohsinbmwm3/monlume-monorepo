import Foundation

/// Decides what a statement line is. Deliberately conservative: anything unrecognised is a plain purchase or refund, and the user can
/// change the category before importing.
enum LineClassifier {
    private static let gst = Pattern(#"\b(i|c|s|ut)?gst\b|\bservice tax\b"#)
    private static let principal = Pattern(#"\bprincipal\b|\bemi\b.*[0-9]{1,2}\s*/\s*[0-9]{1,2}|\binstal?lment\b"#)
    private static let interest = Pattern(#"\binterest\b|\bfinance charges?\b|\bfin(ance)? chgs?\b"#)
    private static let late = Pattern(#"\blate\b.*\b(fee|payment|charges?)\b"#)
    private static let processing = Pattern(#"\bprocessing (fee|charges?)\b"#)
    private static let annual = Pattern(#"\b(annual|joining|renewal|membership)\b.*\b(fees?|charges?)\b"#)
    private static let forex = Pattern(#"\bmark[ -]?up\b|\bforex\b|\bcurrency conversion\b|\bdcc\b"#)
    private static let fee = Pattern(#"\b(fee|fees|surcharge)\b|\b(over ?limit|cash advance|service|return|overdue) charges?\b"#)
    private static let undone = Pattern(#"\b(reversal|reversed|waiver|waived|rev|refund|refunded|cash ?back|charge ?back)\b"#)
    /// Money that came back out: a payment that bounced or a refund that was taken back. It is a debit but not spending.
    private static let bounced = Pattern(#"\b(payment|refund|cash ?back|neft|imps|autopay|auto ?debit|cheque)\b.*\b(reversal|reversed|returned|dishonou?red|bounced)\b|\b(reversal|return|dishonou?r) of (payment|refund|cheque)\b"#)
    private static let emi = Pattern(#"\b(emi)\b|\bconver(ted|sion)\b"#)
    private static let payment = Pattern(#"\bpayments?\b|\bbbps\b|\bneft\b|\bimps\b|\bupi\b|\bautopay\b|\bauto ?debit\b|\bthank you\b|\bbilldesk\b"#)
    private static let instalment = Pattern(#"<?\b([0-9]{1,2})\s*/\s*([0-9]{1,2})\b>?"#)

    static func category(_ title: String, _ direction: LineDirection) -> StatementCategory {
        let charge = gst.matches(title) || interest.matches(title) || late.matches(title) || processing.matches(title) || annual.matches(title) || forex.matches(title) || fee.matches(title)
        if direction == .credit {
            if charge { return .reversal }
            if undone.matches(title) { return .refund }
            if emi.matches(title) { return .emiConversion }
            return payment.matches(title) ? .payment : .refund
        }
        if gst.matches(title) { return .gst }
        if interest.matches(title) { return .financeInterest }
        if late.matches(title) { return .lateFee }
        if processing.matches(title) { return .emiProcessingFee }
        if annual.matches(title) { return .annualFee }
        if forex.matches(title) { return .forexMarkup }
        if principal.matches(title) { return .emiInstalment }
        if fee.matches(title) { return .otherFee }
        if bounced.matches(title) { return .adjustment }
        return .purchase
    }

    static func instalment(_ title: String, _ category: StatementCategory) -> ParsedLine.Instalment? {
        guard category == .emiInstalment || category == .financeInterest, let g = instalment.groups(title), let n = Int(g[1]), let t = Int(g[2]), n >= 1, n <= t, t >= 2 else { return nil }
        return .init(number: n, total: t)
    }

    static func withoutInstalment(_ title: String) -> String {
        guard let g = instalment.groups(title), let r = title.range(of: g[0]) else { return title }
        return title.replacingCharacters(in: r, with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Spending category for the ledger. A keyword guess, editable in the ledger.
    static func spending(_ title: String) -> String {
        let t = title.lowercased()
        let words: [(String, [String])] = [
            ("Groceries", ["bigbasket", "blinkit", "zepto", "instamart", "dmart", "grocer", "supermarket", "grofers"]),
            ("Travel", ["irctc", "indigo", "air india", "makemytrip", "goibibo", "cleartrip", "uber", "ola ", "rapido", "hotel", "airlines", "scapia", "redbus"]),
            ("Bills", ["electricity", "airtel", "jio", "vodafone", "broadband", "recharge", "insurance", "gas bill", "bescom", "water bill"]),
            ("Shopping", ["amazon", "flipkart", "myntra", "ajio", "nykaa", "meesho", "croma", "decathlon"]),
        ]
        return words.first { $0.1.contains { t.contains($0) } }?.0 ?? "Other"
    }

    static func tidy(_ s: String) -> String {
        let t = s.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " |·-,"))
        return String((t.isEmpty ? "Transaction" : t).prefix(120))        // the cloud contract allows 120 characters
    }
}

/// Everything that differs between issuers. Adding an issuer means adding one of these, not another parser.
///
/// These describe the general layout of each issuer's statement. They have been tested on synthetic statements only, never on a real
/// one, which is why every import is checked against the statement's own printed totals.
struct CardStatementFormat {
    var issuer: Issuer
    /// All must appear in the document.
    var identify: [String]
    var statementDate: [String]
    var dueDate = [#"payment due date"#, #"due date"#]
    var opening = [#"previous balance"#, #"opening balance"#, #"last statement balance"#, #"previous statement (dues|balance)"#]
    var totalDue = [#"total amount due"#, #"total payment due"#, #"total dues?"#, #"net outstanding balance"#, #"closing balance"#]
    var minimumDue = [#"minimum amount due"#, #"minimum payment due"#, #"min(imum)?\.? (amt|amount|payment)\.? due"#, #"minimum due"#]
    var limit = [#"(?<!available )(total )?credit limit(?! used)( \([a-z ]*\))?"#]
    var available = [#"available credit limit"#, #"available limit"#, #"available credit"#]
    var period = [#"(statement|billing) (period|cycle)"#]
    /// Removed from the start of a description (serial numbers, times).
    var dropPrefix: String?
    /// Removed from the end of a description (reward points, foreign amounts).
    var dropSuffix: String?
    /// Transactions stop at this heading. What follows repeats them in another form, such as an EMI schedule.
    var stopAt: [String] = [#"^\W*(emi summary|emi details|loan summary|emi / personal loan|reward points? summary)"#]

    static let known: [CardStatementFormat] = [
        CardStatementFormat(issuer: .iciciAmazonPay, identify: [#"icici"#, #"credit card|amazon pay"#], statementDate: [#"statement date"#],
                            dropPrefix: #"^[0-9]{8,12}\s+"#, dropSuffix: #"(\s+-?[0-9]{1,6})?(\s+[A-Z]{3}\s+[0-9,]+\.[0-9]{2}|\s+[0-9,]+\.[0-9]{2}\s+[A-Z]{3})?$"#),
        CardStatementFormat(issuer: .scapiaFederal, identify: [#"scapia"#], statementDate: [#"statement date"#, #"statement generated on"#, #"bill date"#],
                            dropPrefix: #"^[·|,\s]*[0-9]{1,2}:[0-9]{2}(:[0-9]{2})?\s*(am|pm)?\s*[·|]?\s*"#),
        CardStatementFormat(issuer: .hsbc, identify: [#"hsbc"#, #"credit card|minimum payment due"#], statementDate: [#"statement date"#]),
        CardStatementFormat(issuer: .rbl, identify: [#"\brbl"#, #"credit card|supercard|min(imum)?\.? (amt|amount)\.? due"#], statementDate: [#"statement date"#, #"bill date"#]),
        // Each amount ends in D or C; reference numbers can precede the description.
        CardStatementFormat(issuer: .sbi, identify: [#"\bsbi\b|\bsbi ?card|state bank of india"#, #"credit card|sbi ?card|minimum amount due"#], statementDate: [#"statement date"#],
                            totalDue: [#"total amount due"#, #"total outstanding"#], dropPrefix: #"^[0-9]{8,23}\s+"#),
        CardStatementFormat(issuer: .other, identify: [#"credit card"#, #"min(imum)?\.? (amt|amount|payment)\.? due"#], statementDate: [#"statement date"#, #"bill date"#, #"statement generated on"#]),
    ]
    /// Transactions name other banks all the time ("ICICI credit card payment"), so only the rest of the document counts. If it names several
    /// issuers, for example in payment instructions, the first one is whose statement it is.
    static func detect(_ t: StatementText) -> CardStatementFormat? {
        let own = t.withoutTransactions, text = own.joined
        func position(_ f: CardStatementFormat) -> String.Index? { text.range(of: f.identify[0], options: [.regularExpression, .caseInsensitive])?.lowerBound }
        let named = known.filter { $0.issuer != .other && $0.identify.allSatisfy(own.contains) }
        return named.min { position($0)! < position($1)! } ?? known.first { $0.issuer == .other && $0.identify.allSatisfy(own.contains) }
    }
}

enum CardStatementParser {
    private static let amountAtEnd = Pattern(#"^(.*?)\s*([+-]?)\s*"# + StatementAmount.currency + #"([+-]?)\s*([0-9][0-9,]*\.[0-9]{2})\s*(CR|DR|C|D)?\.?$"#)
    private static let suffix = Pattern(#"(?:[xX*•]{2,}[\s-]*)+([0-9]{4})(?![0-9])"#)
    private static let anyAmount = Pattern(#"[0-9]\.[0-9]{2}(?![0-9])"#)

    static func parse(_ text: StatementText, format f: CardStatementFormat) -> ParsedCardStatement {
        var s = ParsedCardStatement(issuer: f.issuer)
        s.lastFour = suffix.groups(text.joined)?[1]
        s.statementDate = text.date(f.statementDate)
        let period = self.period(text, f.period)
        s.periodStart = period?.start
        if s.statementDate == nil { s.statementDate = period?.end }
        s.dueDate = text.date(f.dueDate)
        s.openingBalance = text.money(f.opening)
        s.totalDue = text.money(f.totalDue)
        s.minimumDue = text.money(f.minimumDue)
        s.creditLimit = text.money(f.limit).flatMap { $0.paise > 0 ? $0 : nil }

        s.availableLimit = text.money(f.available)

        let stops = f.stopAt.map(Pattern.init)
        var i = 0
        while i < text.lines.count {
            let line = text.lines[i]; i += 1
            if stops.contains(where: { $0.matches(line.text) }) { break }
            guard let (date, rest) = StatementDate.prefix(line.text, statementDate: s.statementDate) else { continue }
            var body = rest
            // A long description can push the amount onto the next line.
            if amountAtEnd.groups(body) == nil, i < text.lines.count, StatementDate.prefix(text.lines[i].text, statementDate: s.statementDate) == nil,
               !body.trimmingCharacters(in: .whitespaces).isEmpty, amountAtEnd.groups(text.lines[i].text) != nil, text.lines[i].page == line.page,
               !text.lines[i].text.lowercased().contains(" due") {
                body += "  " + text.lines[i].text; i += 1
            }
            guard let g = amountAtEnd.groups(body) else {
                if anyAmount.matches(body) { s.unreadRows.append(line.ref) }
                continue
            }
            var title = g[1]
            if let (_, r) = StatementDate.prefix(title, statementDate: s.statementDate) { title = r }        // posting date after the transaction date
            title = title.trimmingCharacters(in: .whitespaces)
            if let p = f.dropPrefix, let r = title.range(of: p, options: [.regularExpression, .caseInsensitive]) { title.removeSubrange(r) }
            if let p = f.dropSuffix, let r = title.range(of: p, options: [.regularExpression, .caseInsensitive]) { title.removeSubrange(r) }
            guard title.contains(where: \.isLetter) else { continue }              // a date and a figure in a summary box
            guard let amount = Money.parse(g[4]), amount.paise > 0 else {
                if Money.parse(g[4]) == nil { s.unreadRows.append(line.ref) }
                continue
            }
            let sign = g[2] + g[3], mark = g[5].uppercased()
            // On a card statement "+" and "-" both mark money coming back; a purchase carries no sign.
            let direction: LineDirection = mark.hasPrefix("C") || (mark.isEmpty && !sign.isEmpty) ? .credit : .debit
            let category = LineClassifier.category(title, direction)
            s.lines.append(ParsedLine(date: date, title: LineClassifier.tidy(title), amount: amount, direction: direction, category: category, sourceRef: line.ref,
                                      instalment: LineClassifier.instalment(title, category)))
        }
        return s
    }

    /// "19 Nov 2026 to 18 Dec 2026", after or below its label.
    private static func period(_ text: StatementText, _ labels: [String]) -> (start: Date, end: Date)? {
        for label in labels {
            for (i, line) in text.lines.enumerated() {
                guard let r = line.text.range(of: label, options: [.regularExpression, .caseInsensitive]) else { continue }
                for candidate in [String(line.text[r.upperBound...])] + text.lines[(i + 1)...].prefix(2).map(\.text) {
                    let t = String(candidate.drop { !$0.isLetter && !$0.isNumber }).replacingOccurrences(of: #"^from\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
                    guard let (a, rest) = StatementDate.prefix(t) else { continue }
                    let after = rest.replacingOccurrences(of: #"^\s*(to|till|-|–)\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
                    if let (b, _) = StatementDate.prefix(after), a <= b { return (a, b) }
                }
            }
        }
        return nil
    }
}
