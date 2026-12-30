import SwiftUI
import Charts

struct LedgerRow: View {
    @Environment(AppStore.self) private var store
    let entry: LedgerEntry
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.kind.symbol).frame(width: 28).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).lineLimit(2)
                Text("\(entry.date.short) · \(store.card(entry.cardID)?.name ?? "Card") · \(entry.kind.label)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            MoneyText(money: entry.kind == .reversal || entry.kind == .refund || entry.kind == .payment ? -entry.amount : entry.amount)
                .fontWeight(.semibold)
        }
        .contentShape(Rectangle())
    }
}

/// Evidence view: source document, formula, verification status.
struct SourceSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let entry: LedgerEntry

    var body: some View {
        NavigationStack {
            List {
                Section("Record") {
                    LabeledContent("Description", value: entry.title)
                    LabeledContent("Date", value: entry.date.short)
                    LabeledContent("Type", value: entry.kind.label)
                    LabeledContent("Category", value: entry.category)
                    MetricRow(title: "Amount", money: entry.amount)
                    HStack { Text("Status"); Spacer(); ProvenanceTag(provenance: entry.provenance) }
                }
                Section("Source") {
                    if let s = store.source(entry.sourceID) {
                        LabeledContent("Document", value: s.title)
                        LabeledContent("Statement date", value: s.statementDate.short)
                        Text(s.note).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        LabeledContent("Source", value: entry.sourceID == "manual" ? "Entered by you" : "Not available")
                    }
                    LabeledContent("Source ID", value: entry.sourceID)
                }
                Section("How it counts") {
                    Text(formula).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Evidence").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var formula: String {
        switch entry.kind {
        case .interest, .fee, .tax: "Added to net billed charges: interest + fees + taxes − linked reversals."
        case .reversal: "Subtracted from net billed charges as a linked reversal."
        case .payment: "A transfer between cash and card. Not counted as spending."
        case .emiConversion: "Reclassifies an earlier purchase as EMI. Not a second purchase."
        case .purchase: "Spending. Not part of the charge audit."
        case .refund: "A refund. Tracked separately from fee reversals."
        }
    }
}

struct LedgerView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var kind: EntryKind?
    @State private var selected: LedgerEntry?

    var body: some View {
        let rows = store.data.entries
            .filter { kind == nil || $0.kind == kind }
            .filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.category.localizedCaseInsensitiveContains(query) }
            .sorted { $0.date > $1.date }
        List {
            if rows.isEmpty {
                ContentUnavailableView.search(text: query)
            }
            ForEach(rows) { e in
                Button { selected = e } label: { LedgerRow(entry: e) }.buttonStyle(.plain)
                    .contextMenu {
                        ForEach(["Groceries", "Shopping", "Travel", "Bills", "Other"], id: \.self) { c in
                            Button(c) { store.recategorise(entryID: e.id, category: c) }
                        }
                    }
            }
        }
        .readableWidth()
        .scrollContentBackground(.hidden).background(Theme.canvas)
        .navigationTitle("Ledger")
        .searchable(text: $query, prompt: "Search merchant or category")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Type", selection: $kind) {
                        Text("All types").tag(EntryKind?.none)
                        ForEach(EntryKind.allCases, id: \.self) { Text($0.label).tag(EntryKind?.some($0)) }
                    }
                } label: { Label("Filter", systemImage: "line.3.horizontal.decrease.circle") }
            }
        }
        .sheet(item: $selected) { SourceSheet(entry: $0) }
    }
}
