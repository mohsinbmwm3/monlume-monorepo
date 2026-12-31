import Foundation

/// A source of financial records. Every source, now or later, produces the same `ParsedDocument`, so the preview, checks, duplicate detection,
/// storage and undo in `ImportPlanner` are shared. A new source supplies only `fetch`.
protocol FinancialDataProvider {
    var descriptor: ProviderDescriptor { get }
    func fetch(_ request: ProviderRequest) async throws -> [ProvidedDocument]
}

struct ProviderDescriptor: Identifiable, Equatable {
    enum Kind: String { case manualImport, email, accountAggregator, billFetch }
    enum Status: Equatable { case ready, notConnected(needs: String) }
    var id: String
    var name: String
    var kind: Kind
    var status: Status
    /// True when the figures come straight from the institution rather than from a document the user supplied.
    var isAuthoritative: Bool
    var detail: String

    var origin: BalanceOrigin.Kind { isAuthoritative ? .provider : .imported }
}

enum ProviderRequest {
    /// The password is used for this one read and never stored.
    case file(Data, password: String?)
}

struct ProvidedDocument: Equatable {
    var document: ParsedDocument
    var source: ImportPlanner.Source
}

enum ProviderError: Error, Equatable {
    /// Readable text that isn't a statement MonLume knows. Carries its layout with every value removed.
    case unrecognised(layout: String)
}

/// Files the user picks or shares into the app.
struct ManualImportProvider: FinancialDataProvider {
    static let id = "manual-import"
    let descriptor = ProviderDescriptor(id: Self.id, name: "Statement files", kind: .manualImport, status: .ready, isAuthoritative: false,
                                        detail: "PDF and CSV statements you choose. Read on this device; the file and its password aren't kept.")

    func fetch(_ request: ProviderRequest) async throws -> [ProvidedDocument] {
        guard case .file(let data, let password) = request else { return [] }
        let parsed: ParsedDocument, layout: String
        switch try StatementFileReader.read(data, password: password) {
        case .text(let t):
            layout = t.anonymisedLayout
            guard let d = StatementParser.parse(t) else { throw ProviderError.unrecognised(layout: layout) }
            parsed = d
        case .csv(let c):
            layout = StatementText(plain: CSVStatementParser.rows(c).prefix(60).map { $0.joined(separator: "  ") }.joined(separator: "\n")).anonymisedLayout
            guard let d = CSVStatementParser.parse(c) else { throw ProviderError.unrecognised(layout: layout) }
            parsed = d
        }
        if parsed.lineCount == 0 { throw ProviderError.unrecognised(layout: layout) }
        return [ProvidedDocument(document: parsed, source: .init(providerID: descriptor.id, contentSHA256: Hashing.sha256Hex(data), origin: descriptor.origin))]
    }
}

/// Sources MonLume is designed for but not connected to. Listed so the app can say so plainly; none of them can fetch anything.
/// See docs/DATA-SOURCES.md for what each one needs.
enum PlannedProviders {
    static let all: [ProviderDescriptor] = [
        ProviderDescriptor(id: "gmail", name: "Gmail statements", kind: .email, status: .notConnected(needs: "A Google Cloud project and Google's review for reading mail"),
                           isAuthoritative: false, detail: "Would find statement emails you approve."),
        ProviderDescriptor(id: "account-aggregator", name: "Bank accounts (Account Aggregator)", kind: .accountAggregator, status: .notConnected(needs: "An agreement with a regulated financial information user"),
                           isAuthoritative: true, detail: "Would fetch balances and transactions with your consent."),
        ProviderDescriptor(id: "bill-fetch", name: "Credit card bills", kind: .billFetch, status: .notConnected(needs: "An agreement with a licensed bill payment provider"),
                           isAuthoritative: true, detail: "Would fetch the amount due and due date."),
    ]
}
