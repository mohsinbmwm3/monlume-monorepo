import Foundation

/// A source of financial records. Every source, now or later, produces the same `ParsedDocument`, so the preview, checks, duplicate detection,
/// storage and undo in `ImportPlanner` are shared. A new source supplies only `fetch`.
protocol FinancialDataProvider {
    var descriptor: ProviderDescriptor { get }
    func fetch(_ request: ProviderRequest) async throws -> [ProvidedDocument]
}

struct ProviderDescriptor: Identifiable, Equatable {
    enum Kind: String { case manualImport, email }
    var id: String
    var name: String
    var kind: Kind
    var detail: String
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
    var descriptor = ProviderDescriptor(id: Self.id, name: "Statement files", kind: .manualImport,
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
        return [ProvidedDocument(document: parsed, source: .init(providerID: descriptor.id, contentSHA256: Hashing.sha256Hex(data)))]
    }
}
