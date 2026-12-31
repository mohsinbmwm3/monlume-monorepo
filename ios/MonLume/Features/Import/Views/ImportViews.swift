import SwiftUI
import UniformTypeIdentifiers

/// Opens the Files picker. Without an encrypted vault it explains why instead.
struct ImportStatementButton: View {
    @Environment(AppStore.self) private var store
    @Environment(StatementImporter.self) private var importer
    @State private var picking = false
    var title = "Import statement"
    var insideSettings = false
    var body: some View {
        Button { if store.canImport { picking = true } } label: { Label(title, systemImage: "square.and.arrow.down") }
            .disabled(!store.canImport)
            .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf, .commaSeparatedText, .plainText]) { r in
                if case .success(let url) = r { Task { await importer.open(url, insideSettings: insideSettings) } }
            }
    }
}

struct ImportSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(StatementImporter.self) private var importer
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Group {
                switch importer.phase {
                case .idle, .reading: ProgressView("Reading statement…").frame(maxWidth: .infinity, maxHeight: .infinity)
                case .password(let wrong): passwordForm(wrong: wrong)
                case .preview: if importer.card != nil { CardImportPreview() } else { BankImportPreview() }
                case .failed(let message, let layout): failed(message, layout)
                case .done(let r): done(r)
                }
            }
            .background(Theme.canvas)
            .navigationTitle("Import statement").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if case .done = importer.phase { ToolbarItem(placement: .confirmationAction) { Button("Done") { importer.isPresented = false } } }
                else { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { importer.isPresented = false } } }
                if importer.phase == .preview { ToolbarItem(placement: .confirmationAction) { Button("Import") { importer.save() }.disabled(!importer.canSave) } }
            }
        }
        .interactiveDismissDisabled(importer.phase == .preview)
        .onDisappear { password = "" }
    }

    private func passwordForm(wrong: Bool) -> some View {
        Form {
            Section {
                SecureField("Statement password", text: $password).textContentType(.oneTimeCode).submitLabel(.go).onSubmit(open)      // not offered to the password manager
                if wrong { Text("That password didn't open the file.").font(.footnote).foregroundStyle(Theme.negative) }
                Button("Open statement", action: open).disabled(password.isEmpty)
            } footer: { Text("Your bank's email usually explains the password. MonLume uses it once to open this file and doesn't keep it.") }
        }
        .readableWidth()
    }
    private func open() { let p = password; password = ""; Task { await importer.submit(password: p) } }

    private func failed(_ message: String, _ layout: String?) -> some View {
        ContentUnavailableView {
            Label("Not imported", systemImage: "doc.questionmark")
        } description: {
            Text(message)
            if layout != nil { Text("You can share its layout to help add support. Names, dates, numbers and amounts are removed first; read it before you send it.") }
        } actions: {
            if let layout { ShareLink("Share layout", item: layout) }
        }
    }

    private func done(_ r: ImportRecord) -> some View {
        ContentUnavailableView {
            Label("Imported", systemImage: "checkmark.circle")
        } description: {
            let n = r.entryIDs.count + r.transactionIDs.count
            Text("\(n) transaction\(n == 1 ? "" : "s") added\(r.matchedEntries.isEmpty ? "" : ", \(r.matchedEntries.count) matched to ones you entered"). You can undo this in Settings, under Data sources.")
        }
    }
}

private struct CardImportPreview: View {
    @Environment(AppStore.self) private var store
    @Environment(StatementImporter.self) private var importer
    @State private var opening: Double?
    @State private var total: Double?
    @State private var date = Date()
    @State private var missing = false

    var body: some View {
        @Bindable var importer = importer
        if let s = importer.card {
            Form {
                Section("Statement") {
                    LabeledContent("Issuer", value: s.issuer.label)
                    if let n = s.lastFour { LabeledContent("Card", value: "•••• \(n)") }
                    dateRow("Statement date", s.statementDate); dateRow("Payment due", s.dueDate)
                    amountRow("Previous balance", s.openingBalance); amountRow("Total due", s.totalDue); amountRow("Minimum due", s.minimumDue)
                    if let l = s.creditLimit { amountRow("Credit limit", l) }
                }
                if missing { completion }
                Section("Save to") {
                    Picker("Card", selection: $importer.cardTarget) {
                        if importer.cardTarget == nil { Text("Choose…").tag(ImportPlanner.CardTarget?.none) }
                        ForEach(store.data.cards) { Text($0.name).tag(ImportPlanner.CardTarget?.some(.existing($0.id))) }
                        Text("New card").tag(ImportPlanner.CardTarget?.some(.new(name: "")))
                    }
                    if case .new? = importer.cardTarget { TextField("Card name", text: $importer.newName) }
                }
                switch importer.cardPlan {
                case .success(let p)?: result(p)
                case .failure(let e)?: Section { Text(e.userMessage).foregroundStyle(Theme.negative) }
                case nil: EmptyView()
                }
                ProblemConfirmation()
                Section("By type") {
                    ForEach(StatementCategory.allCases.filter { c in s.lines.contains { $0.category == c } }) { c in
                        amountRow(c.label, s.lines.filter { $0.category == c }.map(\.amount).total())
                    }
                }
                Section("Transactions (\(s.lines.count))") {
                    ForEach(s.lines) { l in
                        VStack(alignment: .leading, spacing: 4) {
                            LineRow(line: l, note: note(l))
                            Picker("Type", selection: category(l.id)) { ForEach(StatementCategory.allCases) { Text($0.label).tag($0) } }.font(.caption)
                        }
                    }
                }
            }
            .readableWidth()
            .onAppear { missing = !s.isComplete; date = s.statementDate ?? Date() }
        }
    }

    private var completion: some View {
        Section {
            if importer.card?.statementDate == nil || importer.card?.completedByUser == true { DatePicker("Statement date", selection: $date, in: ...Date(), displayedComponents: .date) }
            MoneyField(title: "Previous balance", rupees: $opening); MoneyField(title: "Total due", rupees: $total)
            Button("Use these figures") {
                importer.card?.statementDate = APIDate(APIDate(date: date).string)?.date ?? date
                if let opening { importer.card?.openingBalance = .fromDouble(opening) }
                if let total { importer.card?.totalDue = .fromDouble(total) }
                importer.card?.completedByUser = true
            }
            .disabled((opening == nil && importer.card?.openingBalance == nil) || (total == nil && importer.card?.totalDue == nil))
        } header: { Text("Missing figures") } footer: { Text("The file doesn't show these. Without them the transactions can still be imported, but the card's balance won't change.") }
    }

    @ViewBuilder private func result(_ p: ImportPlanner.CardPlan) -> some View {
        @Bindable var importer = importer
        Section("What changes") {
            LabeledContent("New transactions", value: "\(p.newCount)")
            if p.duplicateCount > 0 { LabeledContent("Already recorded, skipped", value: "\(p.duplicateCount)") }
            if p.confirmedCount > 0 { LabeledContent("Match ones you entered", value: "\(p.confirmedCount)") }
            if let billed = p.billedAfter, p.isNewest {
                Toggle("Update the card's balance", isOn: $importer.updateBalance)
                if let t = p.typedLater {
                    Text(t.date.map { "You entered this card's balance on \($0.formatted(date: .abbreviated, time: .omitted)), after this statement. It stays unless you turn this on." }
                         ?? "You entered this card's balance yourself. It stays unless you turn this on.").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                if importer.updateBalance {
                    if let c = p.cardID.flatMap(store.card) { amountRow("Billed now", c.remainingBilled) }
                    amountRow("Billed after import", billed)
                    if p.paymentsSince.paise > 0 { Text("Allows for \(shown(p.paymentsSince)) you paid after the statement date.").font(.footnote).foregroundStyle(Theme.secondaryText) }
                }
            } else if p.billedAfter != nil { Text("This is older than a statement you already have, so the card's balance stays as it is.").font(.footnote).foregroundStyle(Theme.secondaryText) }
            if p.statement.difference == .zero { Label("The transactions add up to the total due", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(Theme.positive) }
            ForEach(p.issues, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
        }
    }

    private func note(_ l: ParsedLine) -> String? {
        guard case .success(let p)? = importer.cardPlan else { return nil }
        switch p.matches[l.id] {
        case .duplicate: return "Already recorded"
        case .confirms: return "Matches one you entered"
        case .statementOnly: return "Kept on the statement only"
        default: return nil
        }
    }
    private func category(_ id: String) -> Binding<StatementCategory> {
        Binding { importer.card?.lines.first { $0.id == id }?.category ?? .purchase } set: { new in
            if let i = importer.card?.lines.firstIndex(where: { $0.id == id }) { importer.card?.lines[i].category = new }
        }
    }
    private func shown(_ m: Money) -> String { store.prefs.hideBalances ? "₹ ••••••" : ImportPlanner.exact(m) }
    private func amountRow(_ t: String, _ m: Money?) -> some View { LabeledContent(t, value: m.map(shown) ?? "Not found") }
    private func dateRow(_ t: String, _ d: Date?) -> some View { LabeledContent(t, value: d?.formatted(.dateTime.day().month().year()) ?? "Not found") }
}

private struct BankImportPreview: View {
    @Environment(AppStore.self) private var store
    @Environment(StatementImporter.self) private var importer

    var body: some View {
        @Bindable var importer = importer
        if let s = importer.bank {
            Form {
                Section("Statement") {
                    if let n = s.lastFour { LabeledContent("Account", value: "•••• \(n)") }
                    LabeledContent("Closing balance", value: s.closingBalance.map(shown) ?? "Not found")
                    if let d = s.closingDate { LabeledContent("As of", value: d.formatted(.dateTime.day().month().year())) }
                }
                Section("Save to") {
                    Picker("Account", selection: $importer.accountTarget) {
                        if importer.accountTarget == nil { Text("Choose…").tag(ImportPlanner.AccountTarget?.none) }
                        ForEach(store.data.bankAccounts) { Text("\($0.institution) \($0.name)").tag(ImportPlanner.AccountTarget?.some(.existing($0.id))) }
                        Text("New account").tag(ImportPlanner.AccountTarget?.some(.new(institution: "", name: "")))
                    }
                    if case .new? = importer.accountTarget { TextField("Bank", text: $importer.newInstitution); TextField("Account name", text: $importer.newName) }
                }
                if importer.needsCashAnswer {
                    Section {
                        Picker("Already in your cash?", selection: $importer.cashIncludesAccount) {
                            if importer.cashIncludesAccount == nil { Text("Choose…").tag(Bool?.none) }
                            Text("Yes, take it out").tag(Bool?.some(true)); Text("No, add it").tag(Bool?.some(false))
                        }
                    } footer: { Text("You entered \(shown(store.data.cash)) of cash by hand. If that already includes this account, choose Yes so it isn't counted twice.") }
                }
                switch importer.bankPlan {
                case .success(let p)?:
                    Section("What changes") {
                        LabeledContent("New transactions", value: "\(p.newCount)")
                        if !p.duplicates.isEmpty { LabeledContent("Already recorded, skipped", value: "\(p.duplicates.count)") }
                        if !p.isNewest, s.closingBalance != nil { Text("A newer balance is already recorded, so this one is kept as history.").font(.footnote).foregroundStyle(Theme.secondaryText) }
                        ForEach(p.issues, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
                        Text("If cloud sync is on, the account and its balance are included. Its transactions are only uploaded if you choose that separately.").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                case .failure(let e)?: Section { Text(e.userMessage).foregroundStyle(Theme.negative) }
                case nil: EmptyView()
                }
                ProblemConfirmation()
                Section("Transactions (\(s.lines.count))") {
                    ForEach(s.lines) { l in
                        LineRow(line: l, note: { if case .success(let p)? = importer.bankPlan, p.duplicates.contains(l.id) { return "Already recorded" }; return nil }())
                    }
                }
            }
            .readableWidth()
        }
    }
    private func shown(_ m: Money) -> String { store.prefs.hideBalances ? "₹ ••••••" : ImportPlanner.exact(m) }
}

private struct ProblemConfirmation: View {
    @Environment(StatementImporter.self) private var importer
    var body: some View {
        @Bindable var importer = importer
        if importer.hasProblems {
            Section { Toggle("Import it anyway", isOn: $importer.acceptsProblems) } footer: { Text("Some of this statement may be missing or misread. It will be marked as unverified.") }
        }
        if let e = importer.saveError { Section { Text(e).foregroundStyle(Theme.negative) } }
    }
}

private struct LineRow: View {
    @Environment(AppStore.self) private var store
    var line: ParsedLine
    var note: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(line.title).font(.subheadline)
                Text([line.date.formatted(.dateTime.day().month()), line.instalment.map { "EMI \($0.number) of \($0.total)" }, note].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)
            Text((line.direction == .credit ? "+" : "") + (store.prefs.hideBalances ? "₹ ••••••" : ImportPlanner.exact(line.amount))).font(.subheadline).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Where a balance came from, the date it is true for, and when it was last updated.
struct OriginLabel: View {
    var origin: BalanceOrigin
    var body: some View {
        Label(text, systemImage: origin.kind.symbol).font(.caption).foregroundStyle(Theme.secondaryText)
    }
    private var text: String {
        [origin.kind.label, origin.asOf.map { "as of \($0.formatted(.dateTime.day().month().year()))" },
         origin.updatedAt.map { "updated \($0.formatted(.dateTime.day().month().hour().minute()))" }].compactMap { $0 }.joined(separator: " · ")
    }
}

struct DataSourcesView: View {
    @Environment(AppStore.self) private var store
    @Environment(GmailImporter.self) private var gmail
    @State private var undoing: ImportRecord?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                ImportStatementButton(insideSettings: true)
                if !store.canImport { Text(store.isDemo ? "You're viewing demo data. Statements can only be added to your own data, in the encrypted vault." : ImportStoreError.needsVault.userMessage).font(.footnote).foregroundStyle(Theme.secondaryText) }
            } footer: { Text("PDF or CSV, from Files or shared from another app. Credit cards: ICICI Amazon Pay, Scapia Federal Bank, HSBC and RBL Bank. Other layouts may work; check the preview.") }
            if let error { Section { Text(error).foregroundStyle(Theme.negative) } }
            if !store.data.cards.isEmpty || !store.data.bankAccounts.isEmpty || store.data.cash.paise > 0 {
                Section("Balances") {
                    ForEach(store.data.cards) { row($0.name, $0.remainingBilled, store.origin(card: $0)) }
                    ForEach(store.data.bankAccounts) { a in if let b = store.data.latestBalance(a.id) { row("\(a.institution) \(a.name)", b.amount, store.origin(balance: b)) } }
                    if store.data.cash.paise > 0 { row("Cash entered by hand", store.data.cash, store.cashOrigin) }
                }
            }
            if !store.data.imports.isEmpty {
                Section("Imports on this device") {
                    ForEach(store.data.imports.sorted { $0.importedAt > $1.importedAt }) { r in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name(r)).font(.subheadline)
                                Text("\(r.statementDate.map { "\(r.providerID == MessagePlanner.providerID ? "Message" : "Statement") \($0.formatted(.dateTime.day().month().year())) · " } ?? "")\(r.entryIDs.count + r.transactionIDs.count) transactions").font(.caption).foregroundStyle(Theme.secondaryText)
                                if let m = r.minimumDue { Text("Minimum due \(store.display(m))").font(.caption).foregroundStyle(Theme.secondaryText) }
                                if !r.issues.isEmpty { Label("Imported with warnings", systemImage: "exclamationmark.triangle").font(.caption) }
                            }
                            Spacer()
                            Button("Undo", role: .destructive) { undoing = r }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            Section { NavigationLink { GmailView() } label: { LabeledContent("Gmail", value: !gmail.isAvailable ? "Not available" : gmail.isConnected ? "Connected" : "Not connected") }; NavigationLink("Bank messages") { MessagesView() } }
            Section {
                ForEach(PlannedProviders.all) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent(p.name, value: "Not available")
                        if case .notConnected(let needs) = p.status { Text("Needs: \(needs)").font(.caption).foregroundStyle(Theme.secondaryText) }
                    }
                }
            } header: { Text("Automatic sources") } footer: { Text("These aren't connected. MonLume never asks for bank passwords, card numbers, CVVs or OTPs.") }
        }
        .readableWidth()
        .navigationTitle("Data sources").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Undo this import?", isPresented: Binding { undoing != nil } set: { if !$0 { undoing = nil } }, titleVisibility: .visible, presenting: undoing) { r in
            Button("Undo import", role: .destructive) { do { try store.undoImport(r.id); error = nil } catch { self.error = StatementImporter.explain(error) } }
        } message: { _ in Text("Its transactions and statement are removed, and balances go back unless you've changed them since.") }
    }

    private func row(_ title: String, _ m: Money, _ o: BalanceOrigin) -> some View {
        VStack(alignment: .leading, spacing: 4) { LabeledContent(title) { MoneyText(money: m) }; OriginLabel(origin: o) }.accessibilityElement(children: .combine)
    }
    private func name(_ r: ImportRecord) -> String {
        if let id = r.cardID, let c = store.card(id) { return c.name }
        if let id = r.accountID, let a = store.data.bankAccounts.first(where: { $0.id == id }) { return "\(a.institution) \(a.name)" }
        return r.issuer.label
    }
}
