import SwiftUI
import UniformTypeIdentifiers

struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    var bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws { bytes = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}

/// Makes and restores encrypted backups. The user chooses where the file goes; saving it to iCloud Drive makes it a cloud backup that only
/// the passphrase can open.
struct BackupView: View {
    @Environment(AppStore.self) private var store
    @State private var passphrase = ""
    @State private var confirmation = ""
    @State private var suggested = false
    @State private var working = false
    @State private var document: BackupDocument?
    @State private var exporting = false
    @State private var message: String?
    // Restore
    @State private var picking = false
    @State private var file: Data?
    @State private var restorePassphrase = ""
    @State private var found: BackupArchive?

    var body: some View {
        Form {
            if !store.canImport {
                Section { Text(store.isDemo ? "You're viewing demo data. There's nothing of yours to back up." : "Set up the encrypted vault first.").foregroundStyle(Theme.secondaryText) }
            } else { create; restore }
            if let message { Section { Text(message) } }
        }
        .readableWidth()
        .navigationTitle("Backup").navigationBarTitleDisplayMode(.inline)
        .disabled(working)
        .overlay { if working { ProgressView().controlSize(.large) } }
        .fileExporter(isPresented: $exporting, document: document, contentType: .data, defaultFilename: "MonLume-\(APIDate(date: Date()).string).monlumebackup") { r in
            document = nil
            if case .success = r { message = "Backup saved. Keep the passphrase somewhere other than this phone."; passphrase = ""; confirmation = ""; suggested = false }
            else { message = "The backup wasn't saved." }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { r in if case .success(let url) = r { choose(url) } }
        .confirmationDialog("Replace what's on this phone?", isPresented: Binding { found != nil } set: { if !$0 { found = nil } }, titleVisibility: .visible, presenting: found) { a in
            Button("Replace with backup", role: .destructive) { apply(a) }
        } message: { a in Text("Backup from \(a.createdAt.formatted(date: .abbreviated, time: .shortened)): \(Self.summary(a.data)).\n\nNow on this phone: \(Self.summary(store.data)). This will be replaced.\(store.sync == nil ? "" : " Cloud sync will be turned off on this phone; your cloud copy isn't changed.")") }
        .onDisappear { passphrase = ""; confirmation = ""; restorePassphrase = ""; file = nil; document = nil }
    }

    private var create: some View {
        Section {
            if suggested {
                LabeledContent("Passphrase") { Text(passphrase).font(.body.monospaced()).textSelection(.enabled) }
                Toggle("I've written this down", isOn: Binding { confirmation == passphrase } set: { confirmation = $0 ? passphrase : "" })
            } else {
                SecureField("Passphrase", text: $passphrase).textContentType(.newPassword)
                SecureField("Repeat passphrase", text: $confirmation).textContentType(.newPassword)
            }
            Button(suggested ? "Choose my own" : "Suggest a strong one") { suggested.toggle(); confirmation = ""; passphrase = suggested ? BackupCrypto.suggestedPassphrase() : "" }
            Button("Create backup…", action: make).disabled(passphrase.count < BackupCrypto.minimumPassphrase || passphrase != confirmation)
        } header: { Text("Back up") } footer: {
            Text("Includes everything on this phone, also what cloud sync can leave out: bank transactions, import history and where balances came from. The file is encrypted before you save it. Choose iCloud Drive to keep it if you lose your phone. Without the passphrase nobody can open it, including us.")
        }
    }

    private var restore: some View {
        Section {
            Button(file == nil ? "Choose backup…" : "Choose another backup…") { picking = true }
            if file != nil {
                SecureField("Backup passphrase", text: $restorePassphrase).textContentType(.password)
                Button("Open backup", action: open).disabled(restorePassphrase.isEmpty)
            }
        } header: { Text("Restore") } footer: { Text("You'll see what's in the backup before anything is replaced.") }
    }

    private func make() {
        let data = store.data, prefs = store.prefs, secret = passphrase
        run({ try BackupArchive.seal(data: data, prefs: prefs, passphrase: secret) }) { document = BackupDocument(bytes: $0); exporting = true }
    }
    private func choose(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        message = nil; restorePassphrase = ""
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > BackupCrypto.maxBytes { message = BackupArchive.explain(BackupCrypto.Failure.tooLarge); return }
        file = try? Data(contentsOf: url)
        if file == nil { message = "That file couldn't be read." }
    }
    private func open() {
        guard let f = file else { return }
        let secret = restorePassphrase; restorePassphrase = ""
        run({ try BackupArchive.open(f, passphrase: secret) }) { found = $0 }
    }
    private func apply(_ a: BackupArchive) {
        do { try store.restore(a); file = nil; message = "Restored: \(Self.summary(a.data))." } catch { message = BackupArchive.explain(error) }
    }
    /// Deriving the key takes a moment by design, so it stays off the main thread.
    private func run<T>(_ work: @escaping () throws -> T, then: @escaping (T) -> Void) {
        working = true; message = nil
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try work() } }.value
            working = false
            switch r { case .success(let v): then(v); case .failure(let e): message = BackupArchive.explain(e) }
        }
    }
    static func summary(_ d: FinanceData) -> String {
        [(d.cards.count, "card"), (d.bankAccounts.count, "bank account"), (d.statements.count, "statement"), (d.entries.count + d.bankTransactions.count, "transaction"), (d.holdings.count, "investment")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: ", ").nonEmpty ?? "no records"
    }
}
private extension String { var nonEmpty: String? { isEmpty ? nil : self } }
