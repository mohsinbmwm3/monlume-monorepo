import Foundation

/// What MonLume remembers about Gmail between scans, kept in the encrypted vault. No message text, subject or sender is kept.
struct MailScanState: Codable, Equatable {
    var address: String
    var lastScan: Date?
    /// The oldest email still waiting for a decision, so the next scan doesn't start after it.
    var waitingSince: Date?
    /// Attachments already imported or dismissed, by `StatementMail.id`, with the email's date.
    var handled: [String: Date] = [:]
}

/// An attachment that looks like a statement, before it has been opened.
struct StatementMail: Identifiable, Equatable {
    /// Gmail's message id and the part's position. The attachment id isn't used: Gmail changes it between requests.
    var id: String
    var date: Date
    var subject: String
    var sender: String
    var filename: String
    /// The bank whose domain it came from, if Gmail confirmed the sender. nil for forwarded mail and anyone else.
    var bank: Bank?

    struct Bank: Equatable { var name: String, issuer: Issuer, domains: [String] }

    /// Where statements are expected from. Adding a bank means adding a line. These are the banks' public domains; the exact sender addresses
    /// have not been checked against real statement emails. Mail from elsewhere is still found by its subject.
    static let banks: [Bank] = [
        Bank(name: "ICICI Bank", issuer: .iciciAmazonPay, domains: ["icicibank.com", "icici.bank.in"]),
        Bank(name: "Scapia", issuer: .scapiaFederal, domains: ["scapia.cards", "federalbank.co.in", "federal.bank.in"]),
        Bank(name: "HSBC", issuer: .hsbc, domains: ["hsbc.co.in", "hsbc.com", "hsbc.bank.in"]),
        Bank(name: "RBL Bank", issuer: .rbl, domains: ["rblbank.com", "rbl.bank.in"]),
        Bank(name: "HDFC Bank", issuer: .other, domains: ["hdfcbank.net", "hdfcbank.com", "hdfcbank.bank.in"]),
        Bank(name: "State Bank of India", issuer: .other, domains: ["sbi.co.in", "sbicard.com", "sbi.bank.in"]),
        Bank(name: "Axis Bank", issuer: .other, domains: ["axisbank.com", "axis.bank.in"]),
        Bank(name: "Kotak Mahindra Bank", issuer: .other, domains: ["kotak.com", "kotak.bank.in"]),
    ]

    /// Gmail search text. Braces mean "any of".
    static func query(since: Date) -> String {
        let from = banks.flatMap(\.domains).map { "from:\($0)" }.joined(separator: " ")
        return "has:attachment {filename:pdf filename:csv} {\(from) subject:statement subject:e-statement subject:estatement} after:\(Int(since.timeIntervalSince1970)) -in:drafts -in:sent"
    }

    static func start(months: Int, now: Date) -> Date { Reconciliation.calendar.date(byAdding: .month, value: -months, to: Reconciliation.calendar.startOfDay(for: now))! }

    /// Where the next scan starts: a few days before the last one, because mail can arrive late, or earlier if something is still waiting.
    static func resume(_ s: MailScanState) -> Date? {
        guard let last = s.lastScan else { return nil }
        return min(last.addingTimeInterval(-3 * 86_400), s.waitingSince ?? last)
    }

    private static let statement = Pattern(#"\be?-?statements?\b|\bstatement"#)
    /// Attachments banks add to a statement email, and other documents that are called statements.
    private static let other = Pattern(#"\b(terms|conditions|t ?& ?c|mitc|tariff|brochure|offer|policy|holding|demat|mutual fund|contract note|dividend|tax|form 16|interest certificate)\b"#)

    /// "HSBC <statements@mail.hsbc.co.in>" → "mail.hsbc.co.in". The address is the last thing in angle brackets, whatever the display name says.
    static func domain(_ from: String) -> String {
        var a = from
        if let open = from.lastIndex(of: "<"), let close = from.lastIndex(of: ">"), open < close { a = String(from[from.index(after: open)..<close]) }
        return a.split(separator: "@").count == 2 ? a.split(separator: "@")[1].trimmingCharacters(in: .whitespaces).lowercased() : ""
    }
    static func bank(from: String) -> Bank? {
        let d = domain(from)
        return banks.first { $0.domains.contains { d == $0 || d.hasSuffix("." + $0) } }
    }

    static func isStatement(filename: String, mimeType: String, subject: String) -> Bool {
        let f = filename.lowercased().replacingOccurrences(of: "_", with: " ")
        guard f.hasSuffix(".pdf") || f.hasSuffix(".csv") || mimeType.lowercased() == "application/pdf" else { return false }
        if other.matches(f) { return false }
        return statement.matches(f) || (statement.matches(subject) && !other.matches(subject))
    }
}

/// Which card or account a statement belongs to, from the bank and the last four digits.
enum StatementMatcher {
    enum Match: Equatable { case existing(String), new, ask }

    static func card(issuer: Issuer, lastFour: String?, in d: FinanceData) -> Match {
        guard let n = lastFour else { return .ask }
        func identities(_ c: CardAccount) -> Set<String> {
            var out = Set(d.imports.filter { $0.cardID == c.id }.compactMap { i in i.lastFour.map { "\(i.issuer.rawValue)/\($0)" } })
            if let i = c.issuer, let l = c.lastFour { out.insert("\(i.rawValue)/\(l)") }
            return out
        }
        let known = d.cards.map { ($0.id, identities($0)) }, same = known.filter { $0.1.contains("\(issuer.rawValue)/\(n)") }
        if same.count == 1 { return .existing(same[0].0) }
        // A card typed by hand might be this one, and so might another card from the same bank: a replacement comes with a new number.
        return same.isEmpty && known.allSatisfy { !$0.1.isEmpty && !$0.1.contains { $0.hasPrefix(issuer.rawValue + "/") } } ? .new : .ask
    }

    static func account(_ b: ParsedBankStatement, in d: FinanceData) -> Match {
        guard let n = b.lastFour else { return .ask }
        let bank = b.institution ?? BankStatementParser.bankName(b.issuer)
        let same = d.bankAccounts.filter { a in a.lastFour == n && (d.imports.contains { $0.accountID == a.id && $0.issuer == b.issuer } || a.institution.lowercased() == bank?.lowercased()) }
        if same.count == 1 { return .existing(same[0].id) }
        return same.isEmpty && bank != nil && d.bankAccounts.allSatisfy { $0.lastFour != nil && $0.lastFour != n } ? .new : .ask
    }
}
