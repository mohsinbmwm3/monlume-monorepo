import Foundation

/// What a backup holds: every financial record on this device, including the ones cloud sync never sends (bank transactions, import
/// history, where balances came from). It holds no sign-in, no sync bookkeeping, no Gmail details, and no vault key.
struct BackupArchive: Codable, Equatable {
    static let currentVersion = 1
    var version = currentVersion
    var createdAt: Date
    var data: FinanceData
    var prefs: Preferences

    enum Failure: Error, Equatable { case newerVersion, inconsistent }

    static func == (a: BackupArchive, b: BackupArchive) -> Bool { a.version == b.version && a.createdAt == b.createdAt && a.data == b.data }

    static func seal(data: FinanceData, prefs: Preferences, passphrase: String, now: Date = Date(), iterations: UInt32 = BackupCrypto.iterations) throws -> Data {
        let file = try BackupCrypto.seal(JSONEncoder().encode(BackupArchive(createdAt: now, data: data, prefs: prefs)), passphrase: passphrase, iterations: iterations)
        // A backup that can't be opened is worse than none, so it is opened once before it is handed over.
        guard try open(file, passphrase: passphrase).data == data else { throw Failure.inconsistent }
        return file
    }

    static func open(_ file: Data, passphrase: String) throws -> BackupArchive {
        let plain = try BackupCrypto.open(file, passphrase: passphrase)
        struct Head: Decodable { var version: Int }
        guard let head = try? JSONDecoder().decode(Head.self, from: plain) else { throw Failure.inconsistent }
        guard head.version <= currentVersion else { throw Failure.newerVersion }
        guard let a = try? JSONDecoder().decode(BackupArchive.self, from: plain), a.data.isConsistent else { throw Failure.inconsistent }
        return a
    }

    static func explain(_ e: Error) -> String {
        switch e {
        case BackupCrypto.Failure.notABackup: "This isn't a MonLume backup."
        case BackupCrypto.Failure.newerVersion, Failure.newerVersion: "This backup was made by a newer version of MonLume. Update the app first."
        case BackupCrypto.Failure.tooLarge: "This backup is too large to open."
        case BackupCrypto.Failure.wrongPassphraseOrDamaged: "The passphrase is wrong, or the file is damaged. Nothing was changed."
        case BackupCrypto.Failure.weakPassphrase: "Use at least \(BackupCrypto.minimumPassphrase) characters."
        case let e as ImportStoreError: e == .needsVault ? "Set up the encrypted vault first. A backup can only be restored into it." : "The restored data couldn't be saved, so nothing was changed."
        default: "The backup couldn't be read. Nothing was changed."
        }
    }
}

extension FinanceData {
    /// Ids are unique and everything that belongs to a card or account points at one that exists.
    var isConsistent: Bool {
        func unique(_ ids: [String]) -> Bool { Set(ids).count == ids.count }
        let c = Set(cards.map(\.id)), a = Set(bankAccounts.map(\.id))
        return unique(cards.map(\.id)) && unique(entries.map(\.id)) && unique(statements.map(\.id)) && unique(bankAccounts.map(\.id)) && unique(balances.map(\.id))
            && unique(bankTransactions.map(\.id)) && unique(imports.map(\.id)) && unique(holdings.map(\.id)) && unique(sources.map(\.id))
            && statements.allSatisfy { c.contains($0.cardID) } && balances.allSatisfy { a.contains($0.accountID) } && bankTransactions.allSatisfy { a.contains($0.accountID) }
    }
}
