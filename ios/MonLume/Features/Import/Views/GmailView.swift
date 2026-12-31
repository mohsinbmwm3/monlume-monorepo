import SwiftUI

/// Connect Gmail, look for statements, and import them.
struct GmailView: View {
    @Environment(AppStore.self) private var store
    @Environment(GmailImporter.self) private var gmail
    @Environment(StatementImporter.self) private var importer
    @State private var consent = false
    @State private var disconnecting = false
    @State private var unlocking: GmailImporter.Item?
    @State private var imported: Int?

    var body: some View {
        @Bindable var gmail = gmail
        Form {
            if !gmail.isAvailable { unavailable }
            else if !store.canImport { Section { Text(store.isDemo ? "You're viewing demo data. Gmail can only be connected to your own data, in the encrypted vault." : ImportStoreError.needsVault.userMessage) } }
            else if !gmail.isConnected { connect }
            else { scan(months: $gmail.months); found; account }
            if let m = gmail.message { Section { Text(m) } }
        }
        .readableWidth()
        .navigationTitle("Gmail").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $consent) { GmailConsentView { consent = false; Task { await gmail.connect() } } }
        .sheet(item: $unlocking) { i in UnlockSheet(item: i) }
        .onChange(of: importer.isPresented) { _, shown in if !shown { gmail.refresh() } }
        .confirmationDialog("Disconnect Gmail?", isPresented: $disconnecting, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await gmail.disconnect() } }
        } message: { Text("MonLume's access is removed at Google. Statements you've imported stay.") }
    }

    private var unavailable: some View {
        Section { Label("Not available in this build", systemImage: "envelope.badge.shield.half.filled") } footer: {
            Text("Reading Gmail needs a Google Cloud project that isn't set up yet. You can still import statement files or share them from Mail.")
        }
    }
    private var connect: some View {
        Section { Button { consent = true } label: { Label("Connect Gmail", systemImage: "envelope") }.disabled(gmail.isBusy) } footer: {
            Text("MonLume looks for card and bank statements in your mail and shows you what it found before importing anything.")
        }
    }

    private func scan(months: Binding<Int>) -> some View {
        Section {
            switch gmail.phase {
            case .searching(let n): progress(n == 0 ? "Searching…" : "Searching… \(n) found", nil)
            case .reading(let done, let total): progress("Opening \(done + 1) of \(total)", Double(done) / Double(max(total, 1)))
            case .connecting: ProgressView()
            case .idle:
                if store.mail?.lastScan != nil { Button("Check for new statements") { gmail.scan(newOnly: true) } }
                Picker("Look back", selection: months) { ForEach(GmailImporter.ranges, id: \.self) { Text($0 == 1 ? "1 month" : "\($0) months").tag($0) } }
                Button("Search \(gmail.months == 1 ? "the last month" : "the last \(gmail.months) months")") { gmail.scan(newOnly: false) }
                if gmail.waitingCount > 0 { Button("Continue with \(gmail.waitingCount) unread") { gmail.resume() } }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let d = store.mail?.lastScan { Text("Last checked \(d.formatted(date: .abbreviated, time: .shortened)).") }
                if gmail.truncated { Text("There were more emails than one search reads. Search a shorter period as well.") }
            }
        }
    }
    private func progress(_ text: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let value { ProgressView(value: value) { Text(text) } } else { HStack { ProgressView(); Text(text) } }
            Button("Cancel", role: .cancel) { gmail.cancel() }.buttonStyle(.borderless)
        }
    }

    @ViewBuilder private var found: some View {
        if gmail.readyCount > 0 {
            Section {
                Button("Import \(gmail.readyCount) statement\(gmail.readyCount == 1 ? "" : "s")") { imported = gmail.importReady() }.disabled(gmail.isBusy)
            } footer: { Text("These add up, come from a confirmed bank address, and belong to a card or account MonLume can tell apart. Look at any of them first by tapping it.\(store.sync?.enabled == true ? " Cloud sync is on, so imported card statements and balances are uploaded." : "")") }
        }
        if let n = imported, n > 0 { Section { Label("\(n) imported. You can undo each one under Data sources.", systemImage: "checkmark.circle") } }
        if !gmail.items.isEmpty {
            Section("Found") {
                ForEach(gmail.items) { i in
                    row(i).swipeActions { if i.state != .imported { Button("Dismiss") { gmail.dismiss(i.id) } } }
                }
            }
        }
    }

    @ViewBuilder private func row(_ i: GmailImporter.Item) -> some View {
        switch i.state {
        case .ready(let d): Button { importer.review(d) } label: { label(i, d.summary, gmail.batchTarget(i) == nil ? "Needs a look" : "Ready", "doc.text") }.buttonStyle(.plain)
        case .locked(let wrong): Button { unlocking = i } label: { label(i, nil, wrong ? "Wrong password. Tap to try again" : "Tap to enter the password", "lock") }.buttonStyle(.plain)
        case .waiting: label(i, nil, "Not opened yet", "clock")
        case .reading: label(i, nil, "Opening…", "arrow.down.circle")
        case .unrecognised: label(i, nil, "Layout not recognised. Nothing was imported", "questionmark.circle")
        case .failed(let m): VStack(alignment: .leading) { label(i, nil, m, "exclamationmark.triangle"); Button("Try again") { gmail.retry(i.id) }.buttonStyle(.borderless).disabled(gmail.isBusy) }
        case .alreadyImported: label(i, nil, "Already imported", "checkmark")
        case .imported: label(i, nil, "Imported", "checkmark.circle")
        }
    }
    private func label(_ i: GmailImporter.Item, _ detail: String?, _ status: String, _ symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(detail ?? i.mail.subject).font(.subheadline)
                Text("\(i.mail.bank?.name ?? "Unconfirmed sender: \(StatementMail.domain(i.mail.sender))") · \(i.mail.date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(Theme.secondaryText)
                Text(status).font(.caption)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private var account: some View {
        Section {
            if let a = gmail.address { LabeledContent("Mailbox", value: a) }
            Button("Connect again") { consent = true }.disabled(gmail.isBusy)
            Button("Disconnect Gmail", role: .destructive) { disconnecting = true }
        }
    }
}

private extension ProvidedDocument {
    var summary: String {
        switch document {
        case .card(let c): [c.issuer.label, c.lastFour.map { "•••• \($0)" }, c.statementDate?.formatted(.dateTime.day().month().year())].compactMap { $0 }.joined(separator: " ")
        case .bank(let b): [b.institution ?? BankStatementParser.bankName(b.issuer) ?? "Bank account", b.lastFour.map { "•••• \($0)" }, b.closingDate?.formatted(.dateTime.day().month().year())].compactMap { $0 }.joined(separator: " ")
        }
    }
}

/// Shown before Google's own page, every time.
private struct GmailConsentView: View {
    @Environment(\.dismiss) private var dismiss
    var agree: () -> Void
    var body: some View {
        NavigationStack {
            Form {
                Section("What MonLume does") {
                    Label("Searches for emails with statements attached", systemImage: "magnifyingglass")
                    Label("Reads the sender, subject, date and attachment names, and downloads statement attachments", systemImage: "paperclip")
                    Label("Opens them on this phone and shows you what it found", systemImage: "iphone")
                }
                Section("What it doesn't do") {
                    Label("Doesn't request the text of any email", systemImage: "text.badge.xmark")
                    Label("Can't send, change or delete mail", systemImage: "envelope.badge.shield.half.filled")
                    Label("Doesn't keep the files or their passwords, or send them or your Gmail access to MonLume's servers", systemImage: "icloud.slash")
                }
                Section { Text("Google's permission covers all your mail, because it has nothing narrower that can read attachments. This is separate from signing in to MonLume. If you've turned on cloud sync, the card statements and balances you import are uploaded like any others.").font(.footnote) }
                Section { Button("Continue to Google", action: agree) }
            }
            .navigationTitle("Connect Gmail").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct UnlockSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(GmailImporter.self) private var gmail
    var item: GmailImporter.Item
    @State private var password = ""
    @State private var others = true
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Statement password", text: $password).textContentType(.oneTimeCode).submitLabel(.go).onSubmit(open)
                    Toggle("Try it on other locked files from this sender", isOn: $others)
                    Button("Open statement", action: open).disabled(password.isEmpty)
                } header: { Text(item.mail.subject) } footer: { Text("Your bank's email usually explains the password. MonLume uses it now and doesn't keep it.") }
            }
            .navigationTitle("Password").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onDisappear { password = "" }
    }
    private func open() { let p = password; password = ""; dismiss(); Task { await gmail.unlock(item.id, password: p, sameSender: others) } }
}
