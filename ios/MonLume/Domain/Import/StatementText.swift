import Foundation

/// Text of a document with enough layout to tell columns apart. Card numbers are masked before anything else sees the text.
struct StatementText: Equatable {
    struct Cell: Equatable {
        var text: String
        var minX: Double, maxX: Double
        var midX: Double { (minX + maxX) / 2 }
    }
    struct Line: Equatable {
        var page: Int, number: Int            // both 1-based
        var cells: [Cell]
        var text: String { cells.map(\.text).joined(separator: "  ") }
        var ref: String { "p\(page) · line \(number)" }
    }
    var lines: [Line]

    init(lines: [Line]) {
        self.lines = lines.map { l in var m = l; m.cells = l.cells.map { Cell(text: Self.maskNumbers($0.text), minX: $0.minX, maxX: $0.maxX) }; return m }
    }

    /// From fixed-width text: two or more spaces separate columns, a form feed separates pages.
    init(plain: String) {
        var out: [Line] = []
        for (p, page) in plain.components(separatedBy: "\u{0C}").enumerated() {
            for (n, raw) in page.components(separatedBy: .newlines).enumerated() {
                var cells: [Cell] = [], start: Int?, end = 0
                let chars = Array(raw)
                func close() { if let s = start { cells.append(Cell(text: String(chars[s..<end]), minX: Double(s), maxX: Double(end))); start = nil } }
                for (i, c) in chars.enumerated() where !c.isWhitespace {
                    if start != nil, i - end >= 2 { close() }
                    if start == nil { start = i }
                    end = i + 1
                }
                close()
                if !cells.isEmpty { out.append(Line(page: p + 1, number: n + 1, cells: cells)) }
            }
        }
        self.init(lines: out)
    }

    var joined: String { lines.map(\.text).joined(separator: "\n") }

    func contains(_ pattern: String) -> Bool { joined.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    /// Everything except rows that start with a date and hold an amount.
    var withoutTransactions: StatementText {
        let anyYear = StatementDate.make(2050, 12, 31), amount = Pattern(#"[0-9]\.[0-9]{2}(?![0-9])"#)
        var out = self; out.lines.removeAll { l in StatementDate.prefix(l.text, statementDate: anyYear).map { amount.matches($0.rest) } ?? false }
        return out
    }

    /// Replaces anything as long as a card number with its last four digits.
    static func maskNumbers(_ s: String) -> String {
        var out = s
        for pattern in [#"(?<![0-9])[0-9]{4}([ -][0-9]{4}){2}[ -][0-9]{3,7}(?![0-9])"#, #"(?<![0-9])[0-9]{4}[ -][0-9]{6}[ -][0-9]{5}(?![0-9])"#, #"(?<![0-9.,])[0-9]{13,19}(?![0-9.,])"#] {
            while let r = out.range(of: pattern, options: .regularExpression) {
                out.replaceSubrange(r, with: "XXXX" + String(out[r].filter(\.isNumber).suffix(4)))
            }
        }
        return out
    }

    /// The layout with every value removed: digits become 9, and words that aren't statement vocabulary become x. Lets the user report a
    /// statement MonLume can't read without revealing anything in it.
    var anonymisedLayout: String {
        let keep: Set<String> = ["statement", "date", "due", "payment", "total", "minimum", "min", "amount", "amt", "balance", "opening", "previous", "closing", "credit", "debit",
                                 "limit", "available", "card", "purchases", "charges", "payments", "credits", "transaction", "transactions", "details", "description", "narration",
                                 "withdrawal", "deposit", "period", "billing", "cycle", "from", "to", "cr", "dr", "rs", "inr", "interest", "gst", "fee", "emi", "reward", "points",
                                 "particulars", "value", "cheque", "ref", "no", "outstanding", "cash", "new", "and", "of", "bank", "icici", "hsbc", "rbl", "sbi", "federal", "scapia", "amazon", "pay",
                                 "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        func hide(_ t: String) -> String {
            var out = "", word = ""
            func flush() { out += keep.contains(word.lowercased()) ? word : String(repeating: "x", count: word.count); word = "" }
            for c in t {
                if c.isLetter { word.append(c); continue }
                flush(); out.append(c.isNumber ? "9" : c)
            }
            flush()
            return out
        }
        return lines.map { l in "p\(l.page) " + l.cells.map { "[\(Int($0.minX))] \(hide($0.text))" }.joined(separator: " | ") }.joined(separator: "\n")
    }
}

/// Regular-expression helper. Patterns are fixed in code; only the text is untrusted.
struct Pattern {
    private let re: NSRegularExpression
    init(_ p: String) { re = try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }     // a bad pattern is a programming error, caught by tests
    /// Capture groups of the first match; index 0 is the whole match, "" for a group that didn't take part.
    func groups(_ s: String) -> [String]? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }
    func matches(_ s: String) -> Bool { groups(s) != nil }
}

/// Dates as Indian statements print them. Day before month, always. Results are noon IST, like every other calendar date in the app.
enum StatementDate {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let numeric = Pattern(#"^\s*([0-9]{1,2})[/.\-]([0-9]{1,2})[/.\-]([0-9]{4}|[0-9]{2})(?![0-9])"#)
    private static let iso = Pattern(#"^\s*([0-9]{4})-([0-9]{2})-([0-9]{2})(?![0-9])"#)
    private static let dayFirst = Pattern(#"^\s*([0-9]{1,2})(?:st|nd|rd|th)?[ \-/]?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*[ ,\-/']*([0-9]{4}|[0-9]{2})(?![0-9:.,])"#)
    private static let monthFirst = Pattern(#"^\s*(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*[ .\-]+([0-9]{1,2})(?:st|nd|rd|th)?[ ,\-]+([0-9]{4})(?![0-9])"#)
    private static let noYear = Pattern(#"^\s*([0-9]{1,2})[ \-]?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)(?![a-z])"#)

    static func make(_ y: Int, _ m: Int, _ d: Int) -> Date? {
        let year = y < 100 ? 2000 + y : y
        guard (2000...2100).contains(year), (1...12).contains(m), (1...31).contains(d) else { return nil }
        let c = DateComponents(year: year, month: m, day: d, hour: 12)
        guard let date = Reconciliation.calendar.date(from: c), Reconciliation.calendar.component(.day, from: date) == d else { return nil }   // no 30 February
        return date
    }

    /// A date at the start of `s`, and what follows it. A date printed without a year is placed in the year before `statementDate`.
    static func prefix(_ s: String, statementDate: Date? = nil) -> (date: Date, rest: String)? {
        func rest(_ whole: String) -> String { String(s.dropFirst(whole.count)) }
        if let g = iso.groups(s), let d = make(Int(g[1])!, Int(g[2])!, Int(g[3])!) { return (d, rest(g[0])) }
        if let g = numeric.groups(s), let d = make(Int(g[3])!, Int(g[2])!, Int(g[1])!) { return (d, rest(g[0])) }
        if let g = dayFirst.groups(s), let m = months.firstIndex(of: g[2].lowercased()), let d = make(Int(g[3])!, m + 1, Int(g[1])!) { return (d, rest(g[0])) }
        if let g = monthFirst.groups(s), let m = months.firstIndex(of: g[1].lowercased()), let d = make(Int(g[3])!, m + 1, Int(g[2])!) { return (d, rest(g[0])) }
        if let ref = statementDate, let g = noYear.groups(s), let m = months.firstIndex(of: g[2].lowercased()) {
            let y = Reconciliation.calendar.component(.year, from: ref)
            for year in [y, y - 1] { if let d = make(year, m + 1, Int(g[1])!), d <= ref { return (d, rest(g[0])) } }
        }
        return nil
    }
    static func whole(_ s: String) -> Date? {
        guard let (d, rest) = prefix(s), rest.trimmingCharacters(in: CharacterSet(charactersIn: " .,;")).isEmpty else { return nil }
        return d
    }
}

/// Amounts as statements print them. Exact: goes through `Money.parse`, never a Double.
enum StatementAmount {
    static let currency = #"(?:₹|`|Rs\.?|INR)?\s*"#            // PDF fonts often turn the rupee sign into a backtick
    private static let value = Pattern(#"^[\s:\-–]*"# + currency + #"([+-]?)\s*"# + currency + #"([0-9][0-9,]*(?:\.[0-9]{1,2})?)\s*(CR|DR)?(?![0-9/A-Za-z%.\-])(.*)$"#)

    /// An amount at the start of `s`. On a card a credit ("CR") is negative, because the balance is what the user owes. In a bank account it
    /// is the other way round: "CR" is money the user has and "DR" is an overdraft.
    static func leading(_ s: String, bank: Bool = false) -> (money: Money, rest: String)? {
        guard let g = value.groups(s), let m = Money.parse(g[2]) else { return nil }
        return (g[1] == "-" || g[3].uppercased() == (bank ? "DR" : "CR") ? -m : m, g[4])
    }
    static func whole(_ s: String, bank: Bool = false) -> Money? {
        guard let (m, rest) = leading(s, bank: bank), rest.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return m
    }
}

extension StatementText {
    /// Finds a labelled value: to the right of its label, or below it in the same column. Labels are tried in order.
    func value<T>(_ labels: [String], leading: (String) -> T?, whole: (String) -> T?) -> T? {
        for label in labels {
            for (i, line) in lines.enumerated() {
                for (c, cell) in line.cells.enumerated() {
                    guard let r = cell.text.range(of: label, options: [.caseInsensitive, .regularExpression]) else { continue }
                    if let v = leading(String(cell.text[r.upperBound...])) { return v }
                    // To the right, unless another label comes first.
                    var next = c + 1
                    while next < line.cells.count, line.cells[next].text.allSatisfy({ !$0.isLetter && !$0.isNumber }) { next += 1 }
                    let tail = cell.text[r.upperBound...].filter { $0.isLetter }
                    if tail.isEmpty, next < line.cells.count, let v = whole(line.cells[next].text) { return v }
                    // Below. Only for short label cells, so a sentence that mentions the label doesn't pick up a stray number.
                    guard cell.text.count <= cell.text.distance(from: r.lowerBound, to: r.upperBound) + 25 else { continue }
                    for below in lines[(i + 1)...].prefix(3) where below.page == line.page {
                        let near = below.cells.filter { $0.maxX > cell.minX && $0.minX < cell.maxX }.min { abs($0.midX - cell.midX) < abs($1.midX - cell.midX) }
                        if let near, let v = whole(near.text) { return v }
                    }
                }
            }
        }
        return nil
    }
    func money(_ labels: [String], bank: Bool = false) -> Money? {
        value(labels, leading: { StatementAmount.leading($0, bank: bank)?.money }, whole: { StatementAmount.whole($0, bank: bank) })
    }
    func date(_ labels: [String]) -> Date? {
        let punctuation = CharacterSet(charactersIn: " :-–")
        return value(labels, leading: { StatementDate.prefix($0.trimmingCharacters(in: punctuation))?.date }, whole: { StatementDate.whole($0.trimmingCharacters(in: punctuation)) })
    }
}
