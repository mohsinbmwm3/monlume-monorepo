import Foundation

/// Bank account statements laid out as a table with a running balance. The direction of each row comes from how the balance moved, which
/// doesn't depend on any bank's column order.
enum BankStatementParser {
    private static let tail = Pattern(#"^(.*?)\s+(?:"# + StatementAmount.currency + #"([0-9][0-9,]*\.[0-9]{2})\s*(CR|DR)?\s+)(-?)"# + StatementAmount.currency + #"([0-9][0-9,]*\.[0-9]{2})\s*(CR|DR)?\.?$"#)
    private static let account = Pattern(#"(?:a/c|account)[^0-9xX*]{0,25}[0-9xX*• ]*?([0-9]{4})(?![0-9])"#)
    private static let openingRow = Pattern(#"\b(opening balance|b/f|brought forward)\b"#)
    /// A row number before the date, as ICICI and others print.
    private static let serial = Pattern(#"^[0-9]{1,4}\.?\s+(?=[0-9]{1,2}[\s/.-])"#)
    /// The other money column, printed as 0.00 or a dash instead of being left empty.
    private static let trailingAmount = Pattern(#"^(.*?)\s+"# + StatementAmount.currency + #"([0-9][0-9,]*\.[0-9]{2}|-)$"#)
    private static let anyAmount = Pattern(#"[0-9]\.[0-9]{2}(?![0-9])"#)

    static func looksLikeOne(_ text: StatementText) -> Bool {
        let t = text.withoutTransactions
        return t.contains(#"\bbalance\b"#) && t.contains(#"withdrawal|deposit|\bdebit\b|\bnarration\b|\bparticulars\b"#) && !t.contains(#"\bmin(imum)?\.? (amt|amount|payment)\.? due|minimum due|total (amount|payment) due|\btotal dues?\b"#)
    }

    static func parse(_ text: StatementText) -> ParsedBankStatement {
        var out = ParsedBankStatement(issuer: issuer(text))
        out.institution = out.issuer == .other ? text.lines.prefix(5).map(\.text).first { $0.range(of: #"\bbank\b"#, options: [.regularExpression, .caseInsensitive]) != nil }.map { String($0.prefix(80)) } : nil
        out.lastFour = account.groups(text.joined)?[1]
        out.openingBalance = text.money([#"opening balance"#, #"balance b/f"#, #"brought forward"#], bank: true)

        struct Row { var date: Date, title: String, amount: Money, mark: String, balance: Money, x: Double, ref: String }
        var rows: [Row] = []
        for line in text.lines {
            var text = line.text
            if StatementDate.prefix(text) == nil || serial.matches(text), let g = serial.groups(text) {
                let shorter = String(text.dropFirst(g[0].count))
                if StatementDate.prefix(shorter) != nil { text = shorter }
            }
            guard let (date, rest) = StatementDate.prefix(text) else { continue }
            if openingRow.matches(rest) { if out.openingBalance == nil, let last = line.cells.last { out.openingBalance = StatementAmount.whole(last.text, bank: true) }; continue }
            guard let g = tail.groups(rest), var amount = Money.parse(g[2]), let bal = Money.parse(g[5]) else {
                if anyAmount.matches(rest) { out.unreadRows.append(line.ref) }
                continue
            }
            var title = g[1], isFirstColumn: Bool?
            if let t = trailingAmount.groups(title), t[2] == "-" || Money.parse(t[2]).map({ $0 == .zero || amount == .zero }) == true {
                title = t[1]
                if amount == .zero, let other = Money.parse(t[2]) { amount = other; isFirstColumn = true } else { isFirstColumn = false }
            }
            guard amount.paise > 0 else { out.unreadRows.append(line.ref); continue }
            if let (_, r) = StatementDate.prefix(title) { title = r }          // value date
            let back = isFirstColumn == true ? 3 : 2, x = line.cells.count >= back ? line.cells[line.cells.count - back].midX : 0
            rows.append(Row(date: date, title: title, amount: amount, mark: g[3].uppercased(), balance: g[4] == "-" || g[6].uppercased() == "DR" ? -bal : bal, x: x, ref: line.ref))
        }
        // Column headings settle the first row when no opening balance is printed.
        let heading = text.lines.first { $0.cells.count >= 3 && $0.text.range(of: #"withdrawal|debit"#, options: [.regularExpression, .caseInsensitive]) != nil && $0.text.range(of: #"deposit|credit"#, options: [.regularExpression, .caseInsensitive]) != nil }
        func column(_ p: String) -> Double? { heading?.cells.first { $0.text.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }?.midX }
        let debitX = column("withdrawal|debit"), creditX = column("deposit|credit")

        assemble(rows.map { r in
            var hint: LineDirection? = r.mark == "CR" ? .credit : r.mark == "DR" ? .debit : nil
            if hint == nil, let d = debitX, let c = creditX, d != c { hint = abs(r.x - d) < abs(r.x - c) ? .debit : .credit }
            return Candidate(date: r.date, title: r.title, amount: r.amount, hint: hint, balance: r.balance, ref: r.ref)
        }, into: &out)
        return out
    }

    struct Candidate { var date: Date, title: String, amount: Money, hint: LineDirection?, balance: Money?, ref: String }

    /// Orders rows oldest first and settles each one's direction from the running balance, then from its column or marker.
    static func assemble(_ rows: [Candidate], into out: inout ParsedBankStatement) {
        var rows = rows
        if let a = rows.first?.date, let b = rows.last?.date, a > b { rows.reverse() }
        else if let a = rows.first, let b = rows.last, a.date == b.date, rows.count > 1, !follows(rows) { let r = Array(rows.reversed()); if follows(r) { rows = r } }
        var previous = out.openingBalance
        for r in rows {
            var direction = r.hint
            if let p = previous, let b = r.balance {
                if p + r.amount == b { direction = .credit } else if p - r.amount == b { direction = .debit } else { out.balanceBreaks += 1 }
            }
            previous = r.balance ?? previous.flatMap { p in direction.map { $0 == .credit ? p + r.amount : p - r.amount } }
            guard let direction else { out.unreadRows.append(r.ref); continue }
            if out.lines.isEmpty, out.openingBalance == nil, let b = r.balance { out.openingBalance = direction == .credit ? b - r.amount : b + r.amount }
            out.lines.append(ParsedLine(date: r.date, title: LineClassifier.tidy(r.title), amount: r.amount, direction: direction,
                                        category: direction == .credit ? .payment : .purchase, sourceRef: r.ref, balanceAfter: r.balance))
        }
        if let last = rows.last, let b = last.balance { out.closingBalance = b; out.closingDate = last.date }
    }
    private static func follows(_ rows: [Candidate]) -> Bool {
        zip(rows, rows.dropFirst()).allSatisfy { a, b in guard let x = a.balance, let y = b.balance else { return false }; return x + b.amount == y || x - b.amount == y }
    }

    static func issuer(_ t: StatementText) -> Issuer {
        let head = StatementText(lines: Array(t.lines.prefix(15))).withoutTransactions.joined
        let names: [(Issuer, String)] = [(.iciciAmazonPay, #"\bicici"#), (.scapiaFederal, #"\bscapia|\bfederal bank"#), (.hsbc, #"\bhsbc"#), (.rbl, #"\brbl"#), (.sbi, #"\bsbi\b|state bank of india"#)]
        return names.compactMap { i, p in head.range(of: p, options: [.regularExpression, .caseInsensitive]).map { (i, $0.lowerBound) } }.min { $0.1 < $1.1 }?.0 ?? .other
    }
    /// The bank's own name: `Issuer` labels name card products.
    static func bankName(_ i: Issuer) -> String? {
        switch i { case .iciciAmazonPay: "ICICI Bank"; case .scapiaFederal: "Federal Bank"; case .hsbc: "HSBC"; case .rbl: "RBL Bank"; case .sbi: "State Bank of India"; case .other: nil }
    }
}

/// CSV exports. Columns are found by name, so any bank's export with recognisable headings works.
enum CSVStatementParser {
    static func rows(_ text: String) -> [[String]] {
        let head = text.prefix(4000)
        let delimiter = [",", ";", "\t", "|"].map(Character.init).max { a, b in head.filter { $0 == a }.count < head.filter { $0 == b }.count } ?? ","
        var out: [[String]] = [], row: [String] = [], field = "", quoted = false
        var it = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").makeIterator(), pushed: Character?
        func endRow() { row.append(field.trimmingCharacters(in: .whitespaces)); field = ""; if row.contains(where: { !$0.isEmpty }) { out.append(row) }; row = [] }
        while let c = pushed ?? it.next() {
            pushed = nil
            if quoted {
                if c != "\"" { field.append(c); continue }
                let n = it.next()
                if n == "\"" { field.append("\"") } else { quoted = false; pushed = n }
            } else if c == "\"", field.allSatisfy(\.isWhitespace) { quoted = true; field = "" }
            else if c == delimiter { row.append(field.trimmingCharacters(in: .whitespaces)); field = "" }
            else if c == "\n" { endRow() }
            else { field.append(c) }
        }
        endRow()
        return out
    }

    private struct Columns { var date: Int, title: Int, amount: Int?, debit: Int?, credit: Int?, mark: Int?, balance: Int? }

    private static func columns(_ row: [String]) -> Columns? {
        let names = row.map { $0.lowercased().filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces) }
        func find(_ p: String) -> Int? { names.firstIndex { $0.range(of: p, options: .regularExpression) != nil } }
        guard let date = find(#"\bdate\b"#), let title = find(#"narration|description|particulars|details|remarks|merchant"#) else { return nil }
        let debit = find(#"withdrawal|^debit|debit amount"#), credit = find(#"deposit|^credit|credit amount"#)
        let amount = names.firstIndex { $0.hasPrefix("amount") || $0.hasPrefix("transaction amount") || $0.hasPrefix("billing amount") && !$0.contains("sign") }
        guard amount != nil || debit != nil && credit != nil else { return nil }
        return Columns(date: date, title: title, amount: amount, debit: debit, credit: credit,
                       mark: find(#"billing ?amount ?sign|^(cr ?dr|dr ?cr|type|transaction type|debit credit)$"#), balance: find(#"balance"#))
    }

    /// nil when no heading row is recognised.
    static func parse(_ csv: String) -> ParsedDocument? {
        let rows = self.rows(csv)
        guard let h = rows.prefix(40).firstIndex(where: { columns($0) != nil }), let col = columns(rows[h]) else { return nil }
        let preamble = StatementText(plain: rows[..<h].map { $0.joined(separator: "  ") }.joined(separator: "\n"))
        let isBank = col.balance != nil
        var candidates: [BankStatementParser.Candidate] = [], unread: [String] = []
        func cell(_ r: [String], _ i: Int?) -> String { i.flatMap { $0 < r.count ? r[$0] : nil } ?? "" }
        for (n, r) in rows[(h + 1)...].enumerated() {
            let ref = "row \(h + n + 2)"
            guard let date = StatementDate.prefix(cell(r, col.date))?.date else { continue }          // totals and footers
            let title = StatementText.maskNumbers(cell(r, col.title))
            func money(_ i: Int?) -> Money? { StatementAmount.whole(cell(r, i), bank: isBank) }
            var amount: Money?, hint: LineDirection?
            if let d = money(col.debit), d.paise != 0 { amount = d; hint = .debit }
            else if let c = money(col.credit), c.paise != 0 { amount = c; hint = .credit }
            else if let a = money(col.amount) {
                amount = a
                let mark = cell(r, col.mark).lowercased()
                // Negative means money out of a bank account, but money back onto a card.
                if mark.hasPrefix("c") { hint = .credit } else if mark.hasPrefix("d") { hint = .debit }
                else if a.isNegative { hint = isBank ? .debit : .credit }
                else if isBank { hint = cell(r, col.amount).uppercased().contains("CR") ? .credit : nil } else { hint = .debit }
            }
            guard let a = amount, a.paise != 0 else { if !r.allSatisfy(\.isEmpty) { unread.append(ref) }; continue }
            candidates.append(.init(date: date, title: title, amount: Money(paise: abs(a.paise)), hint: hint, balance: money(col.balance), ref: ref))
        }
        let who = BankStatementParser.issuer(preamble)
        if isBank {
            var b = ParsedBankStatement(issuer: who)
            b.unreadRows = unread
            b.openingBalance = preamble.money([#"opening balance"#], bank: true)
            BankStatementParser.assemble(candidates, into: &b)
            return .bank(b)
        }
        var s = ParsedCardStatement(issuer: who)
        s.unreadRows = unread
        s.statementDate = preamble.date([#"statement date"#]); s.dueDate = preamble.date([#"payment due date"#, #"due date"#])
        s.openingBalance = preamble.money([#"previous balance"#, #"opening balance"#]); s.totalDue = preamble.money([#"total amount due"#, #"total payment due"#]); s.minimumDue = preamble.money([#"minimum amount due"#, #"minimum payment due"#])
        s.lines = candidates.sorted { $0.date < $1.date }.map { c in
            let d = c.hint ?? .debit, category = LineClassifier.category(c.title, d)
            return ParsedLine(date: c.date, title: LineClassifier.tidy(c.title), amount: c.amount, direction: d, category: category, sourceRef: c.ref, instalment: LineClassifier.instalment(c.title, category))
        }
        return .card(s)
    }
}

enum StatementParser {
    /// nil when the document is neither a card nor a bank statement.
    static func parse(_ text: StatementText) -> ParsedDocument? {
        // First, because a bank account statement usually mentions credit cards too. Read as a card, its balances would become amounts.
        if BankStatementParser.looksLikeOne(text) { return .bank(BankStatementParser.parse(text)) }
        if let f = CardStatementFormat.detect(text) { return .card(CardStatementParser.parse(text, format: f)) }
        return nil
    }
}
