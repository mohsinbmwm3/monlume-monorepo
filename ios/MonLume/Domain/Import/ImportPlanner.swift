import Foundation

/// Works out what an import would change, applies it, and undoes it. Pure: nothing is saved here.
///
/// Rules:
///  - A file, or a statement period, that is already imported is refused.
///  - A transaction already in the ledger is not added twice. One the user typed by hand is confirmed rather than duplicated.
///  - Only a card's newest statement changes its balance. Older ones are history. A balance the user typed after the statement was printed
///    stays unless they choose to replace it.
///  - What doesn't add up is imported as printed and flagged. It is never adjusted to fit.
enum ImportPlanner {
    enum Failure: Error, Equatable {
        case alreadyImported(Date), importedElsewhere, periodExists(Date), nothingToImport, targetMissing
        var userMessage: String {
            switch self {
            case .alreadyImported(let d): "You already imported this file on \(d.formatted(.dateTime.day().month().year()))."
            case .importedElsewhere: "This file was already imported on another of your devices."
            case .periodExists(let d): "This card already has a statement dated \(d.formatted(.dateTime.day().month().year())). Undo that import first if you want to replace it."
            case .nothingToImport: "No transactions or balances were found."
            case .targetMissing: "Choose where this statement belongs."
            }
        }
    }

    /// Where a document came from.
    struct Source: Equatable {
        var providerID: String
        var contentSHA256: String
        var origin: BalanceOrigin.Kind = .imported
    }

    enum CardTarget: Hashable { case existing(String), new(name: String) }
    enum AccountTarget: Hashable { case existing(String), new(institution: String, name: String) }

    enum LineMatch: Equatable { case new, duplicate(String), confirms(String), statementOnly }

    // MARK: Card statements

    struct CardPlan {
        var statement: ParsedCardStatement
        var cardID: String?                       // nil = a new card
        var matches: [String: LineMatch]          // by parsed line id
        var isNewest: Bool
        /// Balance after payments the user recorded since the statement date.
        var billedAfter: Money?
        var paymentsSince: Money
        /// Spending from bank messages after the statement date, less refunds. It isn't on this statement, so it stays unbilled.
        var unbilledSince: Money
        /// The user typed a balance after this statement was printed. It is only replaced if they say so.
        var typedLater: TypedBalance?
        /// Earlier imports to this card were for a different card number.
        var wrongCard: Bool
        var issues: [String]
        struct TypedBalance: Equatable { var date: Date? }
        func count(_ p: (LineMatch) -> Bool) -> Int { matches.values.filter(p).count }
        var newCount: Int { count { $0 == .new } }
        var duplicateCount: Int { count { if case .duplicate = $0 { true } else { false } } }
        var confirmedCount: Int { count { if case .confirms = $0 { true } else { false } } }
    }

    static func sameDay(_ a: Date, _ b: Date) -> Bool { Reconciliation.calendar.isDate(a, inSameDayAs: b) }
    private static func day(_ d: Date) -> Date { Reconciliation.calendar.startOfDay(for: d) }
    private static func normal(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Ledger kind for a line, or nil for lines that only make sense on their statement: an EMI instalment repays an earlier purchase, so
    /// listing it as a transaction would count the spending twice.
    static func entryKind(_ c: StatementCategory) -> EntryKind? {
        switch c {
        case .purchase: .purchase
        case .payment: .payment
        case .refund: .refund
        case .financeInterest: .interest
        case .lateFee, .emiProcessingFee, .annualFee, .forexMarkup, .otherFee: .fee
        case .gst: .tax
        case .reversal: .reversal
        case .emiConversion: .emiConversion
        case .emiInstalment, .adjustment: nil
        }
    }
    private static func isCredit(_ k: EntryKind) -> Bool { [.payment, .refund, .reversal, .emiConversion].contains(k) }

    static func checkFile(_ sha: String, in data: FinanceData) throws {
        if let old = data.imports.first(where: { $0.contentSHA256 == sha }) { throw Failure.alreadyImported(old.importedAt) }
        // Imported on another device and synced here.
        if data.sources.contains(where: { $0.contentSHA256 == sha }) { throw Failure.importedElsewhere }
    }

    static func plan(card s: ParsedCardStatement, target: CardTarget, source: Source, data: FinanceData) throws -> CardPlan {
        try checkFile(source.contentSHA256, in: data)
        guard !s.lines.isEmpty || s.isComplete else { throw Failure.nothingToImport }
        var cardID: String?
        if case .existing(let id) = target { guard data.cards.contains(where: { $0.id == id }) else { throw Failure.targetMissing }; cardID = id }
        let own = data.statements.filter { $0.cardID == cardID }
        if s.isComplete, let end = s.statementDate, let clash = own.first(where: { sameDay($0.periodEnd, end) }) { throw Failure.periodExists(clash.periodEnd) }

        // Each existing entry can account for one line, so two identical purchases on one day both survive.
        var free = data.entries.filter { $0.cardID == cardID }
        var matches: [String: LineMatch] = [:]
        func take(_ l: ParsedLine, _ kind: EntryKind, _ p: (LedgerEntry) -> Bool) -> LedgerEntry? {
            guard let i = free.firstIndex(where: { $0.amount == l.amount && isCredit($0.kind) == isCredit(kind) && p($0) }) else { return nil }
            return free.remove(at: i)
        }
        for l in s.lines {
            guard let kind = entryKind(l.category) else { matches[l.id] = .statementOnly; continue }
            if let e = take(l, kind, { !MessagePlanner.isProvisional($0.sourceID) && sameDay($0.date, l.date) && normal($0.title) == normal(l.title) }) { matches[l.id] = .duplicate(e.id) }
        }
        for l in s.lines where matches[l.id] == nil {
            let kind = entryKind(l.category)!
            // Hand-entered, or from a bank message: the same kind and amount within three days. Banks post later than people pay.
            if let e = take(l, kind, { MessagePlanner.isProvisional($0.sourceID) && $0.kind == kind && abs($0.date.timeIntervalSince(l.date)) <= 3.5 * 86_400 }) { matches[l.id] = .confirms(e.id) }
            else { matches[l.id] = .new }
        }

        let isNewest = s.isComplete && !own.contains { $0.periodEnd > s.statementDate! }
        let confirmed = Set(matches.values.compactMap { if case .confirms(let id) = $0 { id } else { nil } })
        let since = s.statementDate.map { end in
            data.entries.filter { $0.cardID == cardID && $0.kind == .payment && ($0.provenance == .manual || $0.sourceID.hasPrefix(MessagePlanner.prefix)) && !confirmed.contains($0.id) && day($0.date) > day(end) }.map(\.amount).total()
        } ?? .zero
        let unbilled = s.statementDate.map { end in
            data.entries.filter { $0.cardID == cardID && $0.sourceID.hasPrefix(MessagePlanner.prefix) && !confirmed.contains($0.id) && day($0.date) > day(end) }
                .reduce(Int64(0)) { $0 + ($1.kind == .purchase ? $1.amount.paise : $1.kind == .refund ? -$1.amount.paise : 0) }
        } ?? 0
        var issues = issues(s)
        // The same transaction can read differently in a PDF, a CSV and an email. Never merged on a guess, but never added without saying so.
        let alike = s.lines.filter { l in matches[l.id] == .new && take(l, entryKind(l.category)!, { !MessagePlanner.isProvisional($0.sourceID) && sameDay($0.date, l.date) }) != nil }.count
        if alike > 0 { issues.append("\(alike) new transaction\(alike == 1 ? " has" : "s have") the same date and amount as one already recorded, but a different description. Check that \(alike == 1 ? "it isn't" : "they aren't") a duplicate.") }
        let earlier = Set(data.imports.filter { cardID != nil && $0.cardID == cardID }.compactMap(\.lastFour) + data.cards.filter { $0.id == cardID }.compactMap(\.lastFour)), wrongCard = s.lastFour.map { !earlier.isEmpty && !earlier.contains($0) } ?? false
        if wrongCard { issues.append("This file is for a card ending \(s.lastFour!), but earlier imports to this card were for one ending \(earlier.sorted().joined(separator: ", ")).") }

        var typed: CardPlan.TypedBalance?
        if let end = s.statementDate, let c = data.cards.first(where: { $0.id == cardID }), c.remainingBilled != .zero {
            if let o = data.origins[BalanceOrigin.key(card: c.id)], o.amount == c.remainingBilled {
                if o.kind == .manual, let d = o.asOf ?? o.updatedAt, day(d) > day(end) { typed = .init(date: d) }
            } else if c.provenance == .manual { typed = .init(date: nil) }           // typed, but on another device or before dates were kept
        }
        return CardPlan(statement: s, cardID: cardID, matches: matches, isNewest: isNewest, billedAfter: s.isComplete ? max(.zero, s.totalDue! - since) : nil, paymentsSince: since, unbilledSince: Money(paise: max(0, unbilled)),
                        typedLater: isNewest ? typed : nil, wrongCard: wrongCard, issues: issues)
    }

    static func issues(_ s: ParsedCardStatement) -> [String] {
        var out: [String] = []
        if let d = s.difference, d != .zero { out.append("The transactions found don't add up to the total due. The difference is \(exact(d)). Some lines may be missing or misread.") }
        if !s.unreadRows.isEmpty { out.append("\(s.unreadRows.count) row\(s.unreadRows.count == 1 ? "" : "s") couldn't be read (\(s.unreadRows.prefix(3).joined(separator: ", "))).") }
        if s.statementDate == nil { out.append("No statement date was found.") }
        if s.totalDue == nil { out.append("No total due was found.") }
        if s.openingBalance == nil { out.append("No previous balance was found, so the total can't be checked.") }
        if let t = s.totalDue, t.isNegative { out.append("The card is \(exact(-t)) in credit. MonLume shows nothing due.") }
        if s.lines.count > 250 { out.append("This statement has more than 250 lines, so it can't be stored in the cloud. It stays on this device.") }
        if let end = s.statementDate {
            let start = s.periodStart ?? defaultStart(end), earliest = Reconciliation.calendar.date(byAdding: .day, value: -31, to: start)!
            let outside = s.lines.filter { day($0.date) > day(end) || day($0.date) < day(earliest) }.count
            if outside > 0 { out.append("\(outside) line\(outside == 1 ? " is" : "s are") dated outside the statement period. Check the dates.") }
        }
        return out
    }

    /// To the paisa, unlike the rounded figures on dashboards: a difference of 40 paise must not read as zero.
    static func exact(_ m: Money) -> String {
        let p = abs(m.paise)
        return "\(m.isNegative ? "-" : "")\(MoneyFormat.fullString(.rupees(p / 100))).\(String(format: "%02d", Int(p % 100)))"
    }

    private static func defaultStart(_ end: Date) -> Date {
        let cal = Reconciliation.calendar
        return cal.date(byAdding: .day, value: 1, to: cal.date(byAdding: .month, value: -1, to: end)!)!
    }

    @discardableResult
    static func apply(_ plan: CardPlan, newCardName: String?, updateBalance: Bool, source: Source, to data: inout FinanceData, now: Date = Date(),
                      mint: () -> String = { UUID().uuidString }) throws -> ImportRecord {
        try checkFile(source.contentSHA256, in: data)
        let s = plan.statement, sourceID = "src-" + mint()
        var record = ImportRecord(id: sourceID, importedAt: now, providerID: source.providerID, issuer: s.issuer, contentSHA256: source.contentSHA256, lastFour: s.lastFour,
                                  statementDate: s.statementDate, totalDue: s.totalDue, minimumDue: s.minimumDue, issues: plan.issues)
        let cardID: String
        if let id = plan.cardID { guard data.cards.contains(where: { $0.id == id }) else { throw Failure.targetMissing }; cardID = id }
        else {
            guard let name = newCardName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { throw Failure.targetMissing }
            cardID = mint(); record.createdCard = true
            data.cards.append(CardAccount(id: cardID, name: String(name.prefix(80)), limit: s.creditLimit, remainingBilled: .zero, postedUnbilled: .zero, futureEMIPrincipal: .zero,
                                          pending: .zero, dueDate: nil, provenance: .unknown))
        }
        record.cardID = cardID
        if let i = data.cards.firstIndex(where: { $0.id == cardID }), data.cards[i].lastFour == nil, let n = s.lastFour {
            data.cards[i].issuer = s.issuer; data.cards[i].lastFour = n; record.setIdentity = true
        }

        // "Verified" means the document backs it up: its own figures add up.
        let provenance: Provenance = s.difference == .zero && s.unreadRows.isEmpty ? .verified : .unknown
        let end = s.statementDate ?? s.lines.map(\.date).max() ?? now
        data.sources.append(SourceDocument(id: sourceID, title: "\(s.issuer.label) \(s.isComplete ? "statement" : "transactions")", statementDate: end,
                                           note: "Imported \(now.formatted(.dateTime.day().month().year())). The file itself wasn't kept.", contentSHA256: source.contentSHA256))

        var lineIDs: [String: String] = [:]
        for l in s.lines { lineIDs[l.id] = mint() }
        if s.isComplete, let closing = s.totalDue, let opening = s.openingBalance {
            let statementID = "stmt-" + mint()
            data.statements.append(Statement(id: statementID, cardID: cardID, periodStart: min(s.periodStart ?? defaultStart(end), end), periodEnd: end, dueDate: s.dueDate,
                                             openingBalance: opening, printedClosingBalance: closing, sourceID: sourceID, provenance: s.completedByUser ? .manual : provenance,
                                             lines: s.lines.map { StatementLine(id: lineIDs[$0.id]!, statementID: statementID, cardID: cardID, date: $0.date, title: $0.title, amount: $0.amount,
                                                                                direction: $0.direction, category: $0.category, provenance: provenance, sourceRef: $0.sourceRef, linkedLineID: nil) },
                                             minimumDue: s.minimumDue, creditLimit: s.creditLimit, availableLimit: s.availableLimit))
            record.statementID = statementID
        }
        var added: [LedgerEntry] = []
        for l in s.lines {
            guard let kind = entryKind(l.category) else { continue }
            switch plan.matches[l.id] ?? .new {
            case .new:
                added.append(LedgerEntry(id: lineIDs[l.id]!, cardID: cardID, date: l.date, title: l.title, amount: l.amount, kind: kind,
                                         category: kind == .purchase ? LineClassifier.spending(l.title) : kind == .payment ? "Transfer" : "Card charges", sourceID: sourceID, provenance: provenance))
            case .confirms(let id):
                guard let i = data.entries.firstIndex(where: { $0.id == id }) else { continue }
                record.matchedEntries.append(data.entries[i])
                data.entries[i].date = l.date; data.entries[i].sourceID = sourceID; data.entries[i].provenance = provenance
            case .duplicate, .statementOnly: continue
            }
        }
        data.entries.insert(contentsOf: added.sorted { $0.date > $1.date }, at: 0)
        record.entryIDs = added.map(\.id)

        if updateBalance, plan.isNewest, let billed = plan.billedAfter, let i = data.cards.firstIndex(where: { $0.id == cardID }) {
            record.previousCard = data.cards[i]
            data.cards[i].remainingBilled = billed
            data.cards[i].postedUnbilled = plan.unbilledSince    // everything else that was unbilled is on this statement now
            data.cards[i].dueDate = s.dueDate ?? data.cards[i].dueDate
            data.cards[i].limit = s.creditLimit ?? data.cards[i].limit
            data.cards[i].provenance = s.completedByUser ? .manual : provenance == .verified ? .verified : .unknown
            record.appliedCard = data.cards[i]
            data.origins[BalanceOrigin.key(card: cardID)] = BalanceOrigin(kind: plan.paymentsSince == .zero ? source.origin : .calculated, amount: billed, asOf: end, updatedAt: now, sourceID: sourceID)
        }
        data.imports.append(record)
        return record
    }

    // MARK: Bank statements

    struct BankPlan {
        var statement: ParsedBankStatement
        var accountID: String?
        var duplicates: Set<String>               // parsed line ids
        var replaces: Set<String>                 // transactions from bank messages that these lines confirm
        var isNewest: Bool
        var wrongAccount: Bool
        var issues: [String]
        var newCount: Int { statement.lines.count - duplicates.count }
    }

    static func plan(bank s: ParsedBankStatement, target: AccountTarget, source: Source, data: FinanceData) throws -> BankPlan {
        try checkFile(source.contentSHA256, in: data)
        guard !s.lines.isEmpty || s.closingBalance != nil else { throw Failure.nothingToImport }
        var accountID: String?
        if case .existing(let id) = target { guard data.bankAccounts.contains(where: { $0.id == id }) else { throw Failure.targetMissing }; accountID = id }
        var free = data.bankTransactions.filter { $0.accountID == accountID }, duplicates: Set<String> = []
        for l in s.lines {
            if let i = free.firstIndex(where: { $0.amount == l.amount && $0.direction == l.direction && sameDay($0.date, l.date) && normal($0.title) == normal(l.title)
                && ($0.balanceAfter == nil || l.balanceAfter == nil || $0.balanceAfter == l.balanceAfter) }) { free.remove(at: i); duplicates.insert(l.id) }
        }
        // The same movement, already known from a message. The statement's own line takes its place.
        var replaces: Set<String> = []
        for l in s.lines where !duplicates.contains(l.id) {
            if let i = free.firstIndex(where: { $0.sourceID.hasPrefix(MessagePlanner.prefix) && $0.amount == l.amount && $0.direction == l.direction && abs($0.date.timeIntervalSince(l.date)) <= 3.5 * 86_400 }) { replaces.insert(free.remove(at: i).id) }
        }
        var issues: [String] = []
        if s.balanceBreaks > 0 { issues.append("The running balance doesn't follow on \(s.balanceBreaks) row\(s.balanceBreaks == 1 ? "" : "s"). Some transactions may be missing or misread.") }
        if !s.unreadRows.isEmpty { issues.append("\(s.unreadRows.count) row\(s.unreadRows.count == 1 ? "" : "s") couldn't be read (\(s.unreadRows.prefix(3).joined(separator: ", "))).") }
        if s.closingBalance == nil { issues.append("No closing balance was found, so the account balance won't change.") }
        let latest = accountID.flatMap { id in data.balances.filter { $0.accountID == id && $0.adjustment == nil }.map(\.asOf).max() }
        let isNewest = s.closingDate.map { d in latest.map { day($0) <= day(d) } ?? true } ?? false
        if let d = s.closingDate, let c = s.closingBalance, let old = data.balances.first(where: { $0.accountID == accountID && $0.adjustment == nil && sameDay($0.asOf, d) }), old.amount != c {
            issues.append("A different balance, \(exact(old.amount)), is already recorded for the same day. Importing replaces it.")
        }
        let known = data.bankAccounts.first { $0.id == accountID }?.lastFour, wrong = known != nil && s.lastFour != nil && known != s.lastFour
        if wrong { issues.append("This file is for an account ending \(s.lastFour!), but you chose the one ending \(known!).") }
        return BankPlan(statement: s, accountID: accountID, duplicates: duplicates, replaces: replaces, isNewest: isNewest, wrongAccount: wrong, issues: issues)
    }

    /// `cashIncludesAccount`: the hand-entered cash figure already counts this account, so it is reduced to avoid counting the money twice.
    @discardableResult
    static func apply(_ plan: BankPlan, newAccount: (institution: String, name: String)?, cashIncludesAccount: Bool, source: Source, to data: inout FinanceData, now: Date = Date(),
                      mint: () -> String = { UUID().uuidString }) throws -> ImportRecord {
        try checkFile(source.contentSHA256, in: data)
        let s = plan.statement, sourceID = "src-" + mint()
        var record = ImportRecord(id: sourceID, importedAt: now, providerID: source.providerID, issuer: s.issuer, contentSHA256: source.contentSHA256, lastFour: s.lastFour,
                                  statementDate: s.closingDate, issues: plan.issues)
        let accountID: String
        if let id = plan.accountID { guard data.bankAccounts.contains(where: { $0.id == id }) else { throw Failure.targetMissing }; accountID = id }
        else {
            guard let n = newAccount, !n.institution.trimmingCharacters(in: .whitespaces).isEmpty, !n.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure.targetMissing }
            accountID = "acct-" + mint(); record.createdAccount = true
            data.bankAccounts.append(BankAccount(id: accountID, institution: String(n.institution.trimmingCharacters(in: .whitespaces).prefix(80)),
                                                 name: String(n.name.trimmingCharacters(in: .whitespaces).prefix(80)), lastFour: s.lastFour))
        }
        record.accountID = accountID
        let provenance: Provenance = s.balanceBreaks == 0 && s.unreadRows.isEmpty ? .verified : .unknown
        data.sources.append(SourceDocument(id: sourceID, title: "\(s.institution ?? BankStatementParser.bankName(s.issuer) ?? "Bank") account statement",
                                           statementDate: s.closingDate ?? s.lines.map(\.date).max() ?? now, note: "Imported \(now.formatted(.dateTime.day().month().year())). The file itself wasn't kept.", contentSHA256: source.contentSHA256))
        if !plan.replaces.isEmpty {
            record.replacedTransactions = data.bankTransactions.filter { plan.replaces.contains($0.id) }
            data.bankTransactions.removeAll { plan.replaces.contains($0.id) }
        }
        for l in s.lines where !plan.duplicates.contains(l.id) {
            let t = BankTransaction(id: "txn-" + mint(), accountID: accountID, date: l.date, title: l.title, amount: l.amount, direction: l.direction,
                                    category: l.direction == .credit ? "Income or transfer" : LineClassifier.spending(l.title), balanceAfter: l.balanceAfter, sourceID: sourceID, provenance: provenance)
            data.bankTransactions.append(t); record.transactionIDs.append(t.id)
        }
        if let closing = s.closingBalance, let date = s.closingDate {
            record.replacedBalances = data.balances.filter { $0.accountID == accountID && $0.adjustment == nil && sameDay($0.asOf, date) }
            data.balances.removeAll { b in record.replacedBalances.contains { $0.id == b.id } }
            let b = AccountBalance(id: "bal-" + mint(), accountID: accountID, asOf: date, amount: closing, provenance: provenance, sourceID: sourceID)
            data.balances.append(b); record.balanceIDs = [b.id]
            // Payments recorded after this date were calculated from an older balance. Restate them from this one, as new records.
            var running = closing
            for c in data.balances.filter({ $0.accountID == accountID && $0.adjustment != nil && $0.asOf > date }).sorted(by: { $0.asOf < $1.asOf }) where plan.isNewest {
                running = running + c.adjustment!
                data.balances.removeAll { $0.id == c.id }
                data.balances.append(AccountBalance(id: "bal-" + mint(), accountID: accountID, asOf: c.asOf, amount: running, provenance: .estimated, sourceID: c.sourceID, adjustment: c.adjustment))
            }
            if cashIncludesAccount, record.createdAccount {
                record.previousCash = data.cash
                data.cash = max(.zero, data.cash - closing); record.appliedCash = data.cash
                data.origins[BalanceOrigin.cashKey] = BalanceOrigin(kind: .calculated, amount: data.cash, asOf: now, updatedAt: now, sourceID: sourceID)
            }
        }
        data.imports.append(record)
        return record
    }

    // MARK: Undo

    /// Takes an import back out. A figure the user has changed since is left as they set it. Returns false if there is no such import.
    @discardableResult
    static func undo(_ importID: String, in data: inout FinanceData) -> Bool {
        guard let i = data.imports.firstIndex(where: { $0.id == importID }) else { return false }
        let r = data.imports.remove(at: i)
        data.statements.removeAll { $0.id == r.statementID || $0.sourceID == r.id }
        data.sources.removeAll { $0.id == r.id }
        data.entries.removeAll { $0.sourceID == r.id && !r.matchedEntries.map(\.id).contains($0.id) }
        for old in r.matchedEntries { if let j = data.entries.firstIndex(where: { $0.id == old.id }) { data.entries[j] = old } }
        data.bankTransactions.removeAll { $0.sourceID == r.id }
        data.balances.removeAll { r.balanceIDs.contains($0.id) }
        data.balances += r.replacedBalances
        data.bankTransactions += r.replacedTransactions ?? []
        if r.providerID == MessagePlanner.providerID { MessagePlanner.undoCard(r, in: &data) }
        if let id = r.cardID, let j = data.cards.firstIndex(where: { $0.id == id }) {
            let key = BalanceOrigin.key(card: id)
            if let applied = r.appliedCard, let before = r.previousCard, data.cards[j] == applied { data.cards[j] = before; data.origins[key] = nil }
            if r.setIdentity == true { data.cards[j].issuer = nil; data.cards[j].lastFour = nil }
            let used = data.statements.contains { $0.cardID == id } || data.entries.contains { $0.cardID == id } || data.emiPlans.contains { $0.cardID == id } || data.imports.contains { $0.cardID == id }
            if r.createdCard, !used, data.cards[j].exposure == .zero { data.cards.remove(at: j); data.origins[key] = nil }
        }
        if let id = r.accountID, r.createdAccount, !data.imports.contains(where: { $0.accountID == id }), !data.bankTransactions.contains(where: { $0.accountID == id }) {
            data.bankAccounts.removeAll { $0.id == id }; data.balances.removeAll { $0.accountID == id }
        }
        if let before = r.previousCash, data.cash == r.appliedCash { data.cash = before; data.origins[BalanceOrigin.cashKey] = nil }
        return true
    }
}
