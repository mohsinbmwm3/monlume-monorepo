import SwiftUI

/// Paste bank messages, check what MonLume understood, and add them. iOS doesn't let apps read messages, so the user brings them.
struct MessagesView: View {
    @Environment(AppStore.self) private var store
    @State private var text = ""
    @State private var rows: [Row] = []
    @State private var refused: [BankMessageParser.Refusal] = []
    @State private var result: String?
    @FocusState private var typing: Bool

    struct Row: Identifiable { var id: String { message.id }; var message: BankMessage; var target: MessagePlanner.Target?; var date: Date; var include = true }

    var body: some View {
        Form {
            if !store.canImport { Section { Text(store.isDemo ? "You're viewing demo data. Messages can only be added to your own data." : ImportStoreError.needsVault.userMessage) } }
            else {
                Section {
                    PasteButton(payloadType: String.self) { items in read(items.joined(separator: "\n\n")) }
                    TextField("Or type or paste here. Leave an empty line between messages.", text: $text, axis: .vertical).lineLimit(3...10).autocorrectionDisabled().focused($typing)
                    Button("Read messages") { read(text) }.disabled(text.isEmpty)
                } footer: { Text("Copy a message from your bank and paste it here. MonLume reads it on this phone and doesn't keep the text. It can't see your other messages.") }
                ForEach(rows) { section(binding($0)) }
                if !refused.isEmpty { Section("Not used") { ForEach(Array(refused.enumerated()), id: \.offset) { Label($0.element.label, systemImage: "nosign").font(.footnote) } } }
                if !rows.isEmpty {
                    Section { Button("Add \(ready.count) to MonLume", action: add).disabled(ready.isEmpty) } footer: { Text("These count as estimates until a statement confirms them. You can undo each one under Data sources.") }
                }
                if let result { Section { Text(result) } }
            }
        }
        .readableWidth()
        .navigationTitle("Bank messages").navigationBarTitleDisplayMode(.inline)
        .onDisappear { text = ""; rows = []; refused = [] }
    }

    /// By id, not by position: controls read their binding once more after the list has been cleared, and a position would be out of range.
    private func binding(_ row: Row) -> Binding<Row> {
        Binding { rows.first { $0.id == row.id } ?? row } set: { new in if let i = rows.firstIndex(where: { $0.id == row.id }) { rows[i] = new } }
    }

    private func section(_ r: Binding<Row>) -> some View {
        let m = r.wrappedValue.message, status = r.wrappedValue.target.map { MessagePlanner.status(m, date: r.wrappedValue.date, target: $0, in: store.data) }
        return Section {
            LabeledContent(Self.name(m.kind)) { MoneyText(money: m.amount) }
            if m.kind != .statementDue { Text(m.title).font(.subheadline) }
            if let min = m.minimumDue { LabeledContent("Minimum due") { MoneyText(money: min) } }
            if let d = m.dueDate { LabeledContent("Due", value: d.formatted(date: .abbreviated, time: .omitted)) }
            if let a = m.available { LabeledContent(m.isCard ? "Limit left" : "Balance after") { MoneyText(money: a) } }
            DatePicker(m.kind == .statementDue ? "Message date" : "Date", selection: r.date, in: ...Date(), displayedComponents: .date)
            Picker(m.isCard ? "Card" : "Account", selection: r.target) {
                if r.wrappedValue.target == nil { Text("Choose…").tag(MessagePlanner.Target?.none) }
                if m.isCard { ForEach(store.data.cards) { Text($0.name).tag(MessagePlanner.Target?.some(.card($0.id))) } }
                else { ForEach(store.data.bankAccounts) { Text("\($0.institution) \($0.name)").tag(MessagePlanner.Target?.some(.account($0.id))) } }
            }
            switch status {
            case .alreadyRecorded?: Label("Already recorded", systemImage: "checkmark").font(.footnote)
            case .onStatement?: Label("From a period you already have a statement for", systemImage: "checkmark").font(.footnote)
            case .new?: Toggle("Add this", isOn: r.include)
            case nil: Text(m.isCard ? "Choose the card. If it isn't listed, add it first." : "Choose the account. If it isn't listed, import a statement for it first.").font(.footnote)
            }
        } header: { Text([m.bankName, m.lastFour.map { "•••• \($0)" }].compactMap { $0 }.joined(separator: " ")) } footer: { if m.date == nil { Text("The message doesn't give a date. Check the one above.") } }
    }

    private var ready: [Row] { rows.filter { r in r.include && r.target.map { MessagePlanner.status(r.message, date: r.date, target: $0, in: store.data) == .new } == true } }

    private func read(_ s: String) {
        typing = false; text = ""; result = nil; rows = []; refused = []
        for o in BankMessageParser.parse(all: s) {
            switch o {
            case .message(let m) where !rows.contains { $0.id == m.id }: rows.append(Row(message: m, target: MessagePlanner.target(m, in: store.data), date: m.date ?? Date()))
            case .message: break
            case .refused(let r): refused.append(r)
            }
        }
        if rows.isEmpty, refused.isEmpty { result = "There was nothing to read." }
    }

    private func add() {
        let chosen = ready.sorted { $0.date < $1.date }
        do {
            let n = try store.commit { d -> Int in
                var n = 0
                for r in chosen { if let t = r.target, MessagePlanner.status(r.message, date: r.date, target: t, in: d) == .new { try MessagePlanner.apply(r.message, date: r.date, target: t, to: &d); n += 1 } }
                return n
            }
            rows = []; refused = []; result = "\(n) added."
        } catch { result = StatementImporter.explain(error) }
    }
    private static func name(_ k: BankMessage.Kind) -> String {
        switch k { case .cardSpend: "Card purchase"; case .cardPayment: "Card payment"; case .cardRefund: "Card refund"; case .accountDebit: "Money out"; case .accountCredit: "Money in"; case .statementDue: "Card bill" }
    }
}
