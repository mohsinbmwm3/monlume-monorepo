import Foundation
import Observation

/// One statement at a time, from chosen file to saved import. The file and its password live in memory only, and go as soon as the file has
/// been read, the sheet closes, or the app leaves the foreground.
@Observable @MainActor
final class StatementImporter {
    enum Phase: Equatable { case idle, reading, password(wrong: Bool), preview, failed(message: String, layout: String?), done(ImportRecord) }

    private(set) var phase: Phase = .idle
    /// A file shared from another app, waiting for the vault to be unlocked.
    private(set) var hasPending = false
    /// Settings is itself a sheet, so an import started there is shown by Settings rather than by the root view.
    private(set) var insideSettings = false
    var isPresented = false { didSet { if !isPresented, oldValue { reset() } } }

    // Preview
    var card: ParsedCardStatement?
    var bank: ParsedBankStatement?
    var cardTarget: ImportPlanner.CardTarget?
    var accountTarget: ImportPlanner.AccountTarget?
    var newName = ""
    var newInstitution = ""
    /// On, unless it would replace a balance the user typed after the statement was printed. Their own choice wins either way.
    var updateBalance: Bool {
        get { if let balanceChoice { return balanceChoice }; if case .success(let p)? = cardPlan { return p.typedLater == nil }; return true }
        set { balanceChoice = newValue }
    }
    private var balanceChoice: Bool?
    /// Whether hand-entered cash already includes this new account. nil until the user answers.
    var cashIncludesAccount: Bool?
    var acceptsProblems = false
    private(set) var saveError: String?

    @ObservationIgnored private var file: Data?
    @ObservationIgnored private var source: ImportPlanner.Source?
    @ObservationIgnored private var generation = 0
    private let store: AppStore
    private let provider: FinancialDataProvider

    init(store: AppStore, provider: FinancialDataProvider = ManualImportProvider()) { self.store = store; self.provider = provider }

    // MARK: Files in

    /// A file from the picker: read where it is, never copied.
    func open(_ url: URL, insideSettings: Bool = false) async {
        self.insideSettings = insideSettings; isPresented = true
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        await load(Self.bytes(url))
    }

    /// A file handed over by another app. iOS puts a copy in our Inbox, which is deleted as soon as it has been read.
    func receive(_ url: URL, unlocked: Bool) async {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        let result = Self.bytes(url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        if url.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at: url) }
        reset()
        guard unlocked else { if case .success(let d) = result { file = d; hasPending = true }; return }
        isPresented = true
        await load(result)
    }

    /// Continues with a shared file once the vault is open.
    func resumePending() async {
        guard hasPending, let d = file else { return }
        hasPending = false; isPresented = true
        await load(.success(d))
    }

    private static func bytes(_ url: URL) -> Result<Data, StatementFileReader.Failure> {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > StatementFileReader.maxBytes { return .failure(.tooLarge) }
        guard let d = try? Data(contentsOf: url) else { return .failure(.unreadable) }
        return .success(d)
    }

    func load(_ result: Result<Data, StatementFileReader.Failure>) async {
        guard store.canImport else { phase = .failed(message: ImportStoreError.needsVault.userMessage, layout: nil); file = nil; return }
        switch result {
        case .failure(let e): phase = .failed(message: e.userMessage, layout: nil)
        case .success(let d): file = d; await read(password: nil)
        }
    }

    func submit(password: String) async { await read(password: password) }

    private func read(password: String?) async {
        guard let data = file else { return }
        phase = .reading; generation += 1
        let mine = generation, provider = provider
        let outcome = await Task.detached(priority: .userInitiated) { () -> Result<[ProvidedDocument], Error> in
            do { return .success(try await provider.fetch(.file(data, password: password))) } catch { return .failure(error) }
        }.value
        guard mine == generation else { return }              // closed or locked meanwhile
        switch outcome {
        case .success(let docs):
            file = nil
            guard let d = docs.first else { phase = .failed(message: ImportPlanner.Failure.nothingToImport.userMessage, layout: nil); return }
            show(d)
        case .failure(StatementFileReader.Failure.passwordNeeded): phase = .password(wrong: false)
        case .failure(StatementFileReader.Failure.wrongPassword): phase = .password(wrong: true)
        case .failure(ProviderError.unrecognised(let layout)):
            file = nil; phase = .failed(message: "MonLume doesn't recognise this statement's layout, so nothing was imported.", layout: layout)
        case .failure(let e):
            file = nil; phase = .failed(message: (e as? StatementFileReader.Failure)?.userMessage ?? "This file couldn't be read.", layout: nil)
        }
    }

    /// Reviews a document another source has already read.
    func review(_ d: ProvidedDocument) {
        reset(); insideSettings = true; isPresented = true
        show(d)
    }

    // MARK: Preview

    private func show(_ d: ProvidedDocument) {
        source = d.source
        do { try ImportPlanner.checkFile(d.source.contentSHA256, in: store.data) }
        catch { phase = .failed(message: Self.explain(error), layout: nil); return }
        // Only a card or account this same statement series was imported to before is preselected. Anything else would be a guess.
        switch d.document {
        case .card(let c):
            card = c
            switch StatementMatcher.card(issuer: c.issuer, lastFour: c.lastFour, in: store.data) {
            case .existing(let id): cardTarget = .existing(id)
            case .new: cardTarget = .new(name: "")
            case .ask: if store.data.cards.isEmpty { cardTarget = .new(name: "") }
            }
            newName = Self.suggestedName(c)
        case .bank(let b):
            bank = b
            if case .existing(let id) = StatementMatcher.account(b, in: store.data) { accountTarget = .existing(id) } else if store.data.bankAccounts.isEmpty { accountTarget = .new(institution: "", name: "") }
            newInstitution = b.institution ?? BankStatementParser.bankName(b.issuer) ?? ""
            newName = Self.suggestedName(b)
        }
        phase = .preview
    }

    static func suggestedName(_ c: ParsedCardStatement) -> String { [c.issuer == .other ? "Credit card" : c.issuer.label, c.lastFour].compactMap { $0 }.joined(separator: " ") }
    static func suggestedName(_ b: ParsedBankStatement) -> String { ["Account", b.lastFour].compactMap { $0 }.joined(separator: " ") }

    var cardPlan: Result<ImportPlanner.CardPlan, ImportPlanner.Failure>? {
        guard let card, let cardTarget, let source else { return nil }
        return Self.result { try ImportPlanner.plan(card: card, target: cardTarget, source: source, data: store.data) }
    }
    var bankPlan: Result<ImportPlanner.BankPlan, ImportPlanner.Failure>? {
        guard let bank, let accountTarget, let source else { return nil }
        return Self.result { try ImportPlanner.plan(bank: bank, target: accountTarget, source: source, data: store.data) }
    }
    private static func result<T>(_ f: () throws -> T) -> Result<T, ImportPlanner.Failure> {
        do { return .success(try f()) } catch { return .failure(error as? ImportPlanner.Failure ?? .nothingToImport) }
    }

    /// The document's own figures don't agree, or part of it couldn't be read.
    var hasProblems: Bool {
        if case .success(let p)? = cardPlan, p.wrongCard { return true }
        if case .success(let p)? = bankPlan, p.wrongAccount { return true }
        if let c = card { return (c.difference ?? .zero) != .zero || !c.unreadRows.isEmpty }
        if let b = bank { return b.balanceBreaks > 0 || !b.unreadRows.isEmpty }
        return false
    }
    private var isNewAccount: Bool { if case .new? = accountTarget { true } else { false } }
    /// Money in a new account could already be part of the cash figure the user typed. Only they know.
    var needsCashAnswer: Bool { bank?.closingBalance != nil && isNewAccount && store.data.cash.paise > 0 }

    var canSave: Bool {
        guard phase == .preview, !hasProblems || acceptsProblems else { return false }
        let named = !newName.trimmingCharacters(in: .whitespaces).isEmpty
        if case .success? = cardPlan { if case .new? = cardTarget { return named }; return true }
        if case .success? = bankPlan { return isNewAccount ? named && !newInstitution.trimmingCharacters(in: .whitespaces).isEmpty && (!needsCashAnswer || cashIncludesAccount != nil) : true }
        return false
    }

    func save() {
        guard canSave, let source else { return }
        saveError = nil
        do {
            let record: ImportRecord
            if case .success(let plan)? = cardPlan {
                record = try store.commit { try ImportPlanner.apply(plan, newCardName: newName, updateBalance: updateBalance, source: source, to: &$0) }
            } else if case .success(let plan)? = bankPlan {
                record = try store.commit { try ImportPlanner.apply(plan, newAccount: isNewAccount ? (newInstitution, newName) : nil, cashIncludesAccount: cashIncludesAccount == true, source: source, to: &$0) }
            } else { return }
            clearDocument(); phase = .done(record)
        } catch { saveError = Self.explain(error) }
    }

    static func explain(_ e: Error) -> String {
        (e as? ImportPlanner.Failure)?.userMessage ?? (e as? ImportStoreError)?.userMessage ?? "The import didn't finish, so nothing was changed."
    }

    // MARK: Clearing

    /// Drops everything read from the file. Called when the app goes to the background.
    func discard() { if isPresented { isPresented = false } else { reset() } }

    private func reset() { generation += 1; file = nil; hasPending = false; insideSettings = false; clearDocument(); saveError = nil; phase = .idle }
    private func clearDocument() {
        card = nil; bank = nil; source = nil; cardTarget = nil; accountTarget = nil; newName = ""; newInstitution = ""
        balanceChoice = nil; cashIncludesAccount = nil; acceptsProblems = false
    }
}
