import Foundation
import Observation

/// Finds statements in Gmail, opens them on this device, and hands them to the same checks and preview as a chosen file.
///
/// Attachments and passwords live in memory only. They go when a statement is imported, when the app leaves the foreground, and when Gmail is
/// disconnected. Nothing is imported without the user asking for it.
@Observable @MainActor
final class GmailImporter {
    enum Phase: Equatable { case idle, connecting, searching(found: Int), reading(done: Int, of: Int) }
    enum ItemState: Equatable {
        case waiting, reading, locked(wrong: Bool), ready(ProvidedDocument)
        case unrecognised, failed(String)
        case alreadyImported, imported
    }
    struct Item: Identifiable, Equatable { var id: String { mail.id }; var mail: StatementMail; var state: ItemState = .waiting }

    /// Google access, injected so tests never sign in.
    struct Access {
        var connect: () async throws -> Void
        /// False when Google couldn't confirm that access was removed.
        var disconnect: () async -> Bool
        var hasCredential: () -> Bool
    }

    static let providerID = "gmail"
    static let maxMessages = 300
    static let ranges = [1, 3, 6, 12]

    private(set) var phase: Phase = .idle
    private(set) var items: [Item] = []
    private(set) var message: String?
    /// More emails matched than one scan reads.
    private(set) var truncated = false
    var months = 6

    @ObservationIgnored private var files: [String: Data] = [:]                       // password-protected files waiting for a password
    @ObservationIgnored private var attachments: [String: (message: String, attachment: GmailMessage.Attachment)] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var scanStarted: Date?
    private let store: AppStore
    private let access: Access?
    private let gmail: GmailReading?
    private let reader: FinancialDataProvider
    private let now: () -> Date

    init(store: AppStore, access: Access?, gmail: GmailReading?, now: @escaping () -> Date = Date.init) {
        self.store = store; self.access = access; self.gmail = gmail; self.now = now
        reader = ManualImportProvider(descriptor: Self.descriptor)
    }
    static let descriptor = ProviderDescriptor(id: providerID, name: "Gmail statements", kind: .email, status: .ready, isAuthoritative: false,
                                               detail: "Statement attachments in your own mailbox, read on this device.")

    /// False until a Google client id has been supplied for this build.
    var isAvailable: Bool { access != nil && gmail != nil }
    var isConnected: Bool { store.mail != nil }
    var isBusy: Bool { phase != .idle }
    var address: String? { store.mail?.address }
    var readyCount: Int { items.filter { batchTarget($0) != nil }.count }
    var waitingCount: Int { items.filter { $0.state == .waiting }.count }

    // MARK: Connection

    func connect() async {
        guard let access, let gmail, store.canImport, phase == .idle else { return }
        phase = .connecting; message = nil
        defer { phase = .idle }
        do {
            try await access.connect()
            let address = try await gmail.address()
            // Another mailbox starts from nothing: what was handled in the first says nothing about this one.
            let old = store.mail
            store.mail = old?.address == address ? old : MailScanState(address: address)
            guard store.save() else { store.mail = old; _ = await access.disconnect(); message = "The connection couldn't be saved. Try again."; return }
            if old?.address != address { clear() }
        } catch OAuthError.cancelled {
        } catch OAuthError.providerError("access_denied") { message = "You didn't allow access, so Gmail isn't connected."
        } catch OAuthError.scopeNotGranted { message = "MonLume needs permission to read mail to find statements. Gmail isn't connected."
        } catch { _ = await access.disconnect(); message = (error as? GmailError)?.userMessage ?? "Google sign-in didn't finish. Try again." }
    }

    /// Imported records stay: they are the user's, and each can be undone on its own.
    func disconnect() async {
        cancel(); clear()
        store.mail = nil; store.save()
        let confirmed = await access?.disconnect() ?? true
        message = confirmed ? "Gmail is disconnected and MonLume's access has been removed." : "Gmail is disconnected on this phone. Google couldn't be reached, so also remove MonLume at myaccount.google.com/connections."
    }

    /// Everything was deleted or replaced, or the app was reinstalled: access without a vault that knows about it must not linger.
    func removeStrayAccess() async {
        guard store.storeFailure == nil, store.mail == nil, phase == .idle, let access, access.hasCredential() else { return }
        clear(); _ = await access.disconnect()
    }

    // MARK: Scanning

    /// `newOnly` continues from the last scan; otherwise the chosen number of months is searched.
    func scan(newOnly: Bool) {
        start { [self] in await find(newOnly: newOnly) }
    }
    /// Reads whatever hasn't been read yet, for example after leaving the app.
    func resume() { start { [self] in await readWaiting() } }
    func retry(_ id: String) { set(id, .waiting); resume() }

    func cancel() { task?.cancel(); task = nil; phase = .idle; for i in items.indices where items[i].state == .reading { items[i].state = .waiting } }

    /// The app went to the background. Statements that were opened are dropped, and the list stays so the scan can continue.
    func leave() {
        guard phase != .connecting else { return }                 // the sign-in page is on top
        cancel(); files = [:]
        for i in items.indices { switch items[i].state { case .ready, .locked, .reading: items[i].state = .waiting; default: break } }
    }
    /// The vault was locked: the list names banks, so it goes too.
    func clear() { cancel(); files = [:]; attachments = [:]; items = []; truncated = false; message = nil; scanStarted = nil }

    private func start(_ work: @escaping () async -> Void) {
        guard isConnected, gmail != nil, store.canImport, phase == .idle else { return }
        message = nil; phase = .searching(found: 0)
        task = Task { await work(); if !Task.isCancelled { phase = .idle; task = nil } }
    }
    /// For tests.
    func wait() async { await task?.value }

    private func find(newOnly: Bool) async {
        guard let gmail, let state = store.mail else { return }
        let started = now(), since = (newOnly ? StatementMail.resume(state) : nil) ?? StatementMail.start(months: months, now: started)
        do {
            let (ids, more) = try await gmail.search(StatementMail.query(since: since), limit: Self.maxMessages)
            truncated = more
            for id in ids {
                try Task.checkCancellation()
                let m = try await gmail.message(id)
                try Task.checkCancellation()
                for a in m.attachments {
                    let key = "\(m.id)/\(a.partID)"
                    guard state.handled[key] == nil, !items.contains(where: { $0.id == key }), StatementMail.isStatement(filename: a.filename, mimeType: a.mimeType, subject: m.subject) else { continue }
                    attachments[key] = (m.id, a)
                    items.append(Item(mail: StatementMail(id: key, date: m.date, subject: String(m.subject.prefix(200)), sender: String(m.from.prefix(200)), filename: String(a.filename.prefix(120)),
                                                          bank: m.senderVerified ? StatementMail.bank(from: m.from) : nil)))
                    phase = .searching(found: items.count)
                }
            }
            items.sort { $0.mail.date > $1.mail.date }
            // Only a complete search moves the starting point of the next one.
            if !more { scanStarted = started }
            await readWaiting()
            if items.isEmpty, message == nil, !Task.isCancelled { message = newOnly ? "No new statements." : "No statement emails found." }
        } catch { fail(error) }
    }

    private func readWaiting() async {
        guard let gmail else { return }
        let waiting = items.filter { $0.state == .waiting }.map(\.id)
        for (n, id) in waiting.enumerated() {
            guard !Task.isCancelled else { return }
            phase = .reading(done: n, of: waiting.count); set(id, .reading)
            guard let a = attachments[id] else { set(id, .failed("Scan again to find this email.")); continue }
            do {
                let data = try await gmail.attachment(a.attachment, of: a.message, maxBytes: StatementFileReader.maxBytes)
                try Task.checkCancellation()
                await open(id, data, password: nil)
            } catch GmailError.tooLarge { set(id, .failed(GmailError.tooLarge.userMessage))
            } catch GmailError.unavailable { set(id, .failed(GmailError.unavailable.userMessage))          // this one only; carry on with the rest
            } catch { if !Task.isCancelled { set(id, .waiting) }; fail(error); return }
        }
        if !Task.isCancelled { remember() }
    }

    private func fail(_ e: Error) {
        guard !Task.isCancelled, !(e is CancellationError) else { return }
        message = (e as? GmailError)?.userMessage ?? GmailError.unavailable.userMessage
    }
    private func set(_ id: String, _ s: ItemState) { if let i = items.firstIndex(where: { $0.id == id }) { items[i].state = s } }

    private func open(_ id: String, _ data: Data, password: String?) async {
        let reader = reader
        let result = await Task.detached(priority: .userInitiated) { () -> Result<ProvidedDocument?, Error> in
            do { return .success(try await reader.fetch(.file(data, password: password)).first) } catch { return .failure(error) }
        }.value
        guard !Task.isCancelled, items.contains(where: { $0.id == id }) else { return }
        switch result {
        case .success(let d?): files[id] = nil; set(id, isKnown(d) ? .alreadyImported : .ready(d))
        case .success(nil), .failure(ProviderError.unrecognised): files[id] = nil; set(id, .unrecognised)
        case .failure(StatementFileReader.Failure.passwordNeeded): files[id] = data; set(id, .locked(wrong: false))
        case .failure(StatementFileReader.Failure.wrongPassword): files[id] = data; set(id, .locked(wrong: true))
        case .failure(let e): files[id] = nil; set(id, .failed((e as? StatementFileReader.Failure)?.userMessage ?? "This file couldn't be read."))
        }
    }

    /// Tries a password on one file, and on the other locked files from the same bank when asked. It is used now and not kept.
    func unlock(_ id: String, password: String, sameSender: Bool) async {
        guard phase == .idle, let first = items.first(where: { $0.id == id }) else { return }
        let sender = StatementMail.domain(first.mail.sender)
        let ids = [id] + (sameSender ? items.filter { i in if case .locked = i.state { return i.id != id && StatementMail.domain(i.mail.sender) == sender }; return false }.map(\.id) : [])
        for (n, x) in ids.enumerated() {
            guard let data = files[x] else { continue }
            phase = .reading(done: n, of: ids.count)
            let before = items.first { $0.id == x }?.state
            await open(x, data, password: password)
            // Only the file it was typed for is reported as wrong.
            if x != id, let before, items.first(where: { $0.id == x })?.state == .locked(wrong: true) { set(x, before) }
        }
        phase = .idle; remember()
    }

    private func isKnown(_ d: ProvidedDocument) -> Bool {
        do { try ImportPlanner.checkFile(d.source.contentSHA256, in: store.data) } catch { return true }
        // The same statement in another copy, such as a forwarded email.
        guard case .card(let c) = d.document, case .existing(let id) = StatementMatcher.card(issuer: c.issuer, lastFour: c.lastFour, in: store.data) else { return false }
        if case ImportPlanner.Failure.periodExists? = Result(catching: { try ImportPlanner.plan(card: c, target: .existing(id), source: d.source, data: store.data) }).failure as? ImportPlanner.Failure { return true }
        return false
    }

    // MARK: Decisions

    /// Notes statements that were imported from the preview, and saves where the next scan should start.
    func refresh() {
        for i in items.indices { if case .ready(let d) = items[i].state, isKnown(d) { items[i].state = store.data.imports.contains { $0.contentSHA256 == d.source.contentSHA256 } ? .imported : .alreadyImported } }
        remember()
    }
    func dismiss(_ id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var s = store.mail; s?.handled[id] = items[i].mail.date
        files[id] = nil; items.remove(at: i); store.mail = s
        remember()
    }

    private func updated() -> MailScanState? {
        guard var s = store.mail else { return nil }
        for i in items where i.state == .imported || i.state == .alreadyImported { s.handled[i.id] = i.mail.date }
        let open = items.filter { $0.state != .imported && $0.state != .alreadyImported }
        s.waitingSince = open.map(\.mail.date).min()
        if let t = scanStarted { s.lastScan = t }
        // Long enough to cover the longest search, so the list can't grow for ever.
        let oldest = StatementMail.start(months: Self.ranges.max()! + 1, now: now())
        s.handled = s.handled.filter { $0.value > oldest }
        return s
    }
    private func remember() {
        guard let s = updated() else { return }
        store.mail = s; store.save()
    }

    // MARK: Importing several

    /// Where a statement goes without asking. nil when the user has to look at it: something doesn't add up, the sender couldn't be confirmed, or the
    /// card isn't clear.
    enum Target: Equatable { case card(ImportPlanner.CardTarget), account(ImportPlanner.AccountTarget) }
    func batchTarget(_ i: Item) -> Target? {
        guard case .ready(let d) = i.state, i.mail.bank != nil else { return nil }
        return batchTarget(d)
    }
    private func batchTarget(_ d: ProvidedDocument) -> Target? {
        switch d.document {
        case .card(let c):
            guard c.isComplete, c.difference == .zero, c.unreadRows.isEmpty else { return nil }
            switch StatementMatcher.card(issuer: c.issuer, lastFour: c.lastFour, in: store.data) {
            case .existing(let id): return .card(.existing(id))
            case .new: return .card(.new(name: StatementImporter.suggestedName(c)))
            case .ask: return nil
            }
        case .bank(let b):
            guard b.closingBalance != nil, b.balanceBreaks == 0, b.unreadRows.isEmpty else { return nil }
            switch StatementMatcher.account(b, in: store.data) {
            case .existing(let id): return .account(.existing(id))
            // Hand-entered cash might already include a new account.
            case .new where store.data.cash == .zero: return .account(.new(institution: b.institution ?? BankStatementParser.bankName(b.issuer) ?? "", name: StatementImporter.suggestedName(b)))
            default: return nil
            }
        }
    }

    /// Imports everything that is unambiguous, oldest first, each as its own import that can be undone. Returns how many were imported.
    @discardableResult
    func importReady() -> Int {
        guard phase == .idle else { return 0 }
        func date(_ i: Item) -> Date {
            guard case .ready(let d) = i.state else { return i.mail.date }
            switch d.document { case .card(let c): return c.statementDate ?? i.mail.date; case .bank(let b): return b.closingDate ?? i.mail.date }
        }
        // Settled before the first import: afterwards a second card from the same bank would look like a replacement for the first.
        let chosen = items.compactMap { i in batchTarget(i).map { (i, $0) } }.sorted { date($0.0) < date($1.0) }
        var count = 0
        message = nil
        for (item, target) in chosen {
            guard case .ready(let d) = item.state else { continue }
            if isKnown(d) { set(item.id, .alreadyImported); continue }
            let now = now()
            do {
                try store.commit { data in
                    switch (d.document, target) {
                    case (.card(let c), .card(var t)):
                        if case .new = t, case .existing(let id) = StatementMatcher.card(issuer: c.issuer, lastFour: c.lastFour, in: data) { t = .existing(id) }
                        let plan = try ImportPlanner.plan(card: c, target: t, source: d.source, data: data)
                        var name: String?; if case .new(let n) = t { name = n }
                        try ImportPlanner.apply(plan, newCardName: name, updateBalance: plan.typedLater == nil, source: d.source, to: &data, now: now)
                    case (.bank(let b), .account(var t)):
                        if case .new = t, case .existing(let id) = StatementMatcher.account(b, in: data) { t = .existing(id) }
                        let plan = try ImportPlanner.plan(bank: b, target: t, source: d.source, data: data)
                        var new: (institution: String, name: String)?; if case .new(let i, let n) = t { new = (i, n) }
                        try ImportPlanner.apply(plan, newAccount: new, cashIncludesAccount: false, source: d.source, to: &data, now: now)
                    default: throw ImportPlanner.Failure.targetMissing
                    }
                }
                set(item.id, .imported); count += 1
            } catch let e as ImportStoreError { message = e.userMessage; break
            } catch ImportPlanner.Failure.periodExists, ImportPlanner.Failure.alreadyImported { set(item.id, .alreadyImported)
            } catch { continue }                                    // stays in the list to be reviewed
        }
        remember()
        return count
    }
}

private extension Result { var failure: Error? { if case .failure(let e) = self { e } else { nil } } }
