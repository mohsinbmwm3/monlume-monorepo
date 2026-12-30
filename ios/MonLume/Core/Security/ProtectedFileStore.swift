import Foundation

/// Files that hold financial data: written atomically with iOS Data Protection `.complete` and excluded from backup.
/// Data Protection is OS-level file protection tied to the device passcode. It is not developer-controlled database
/// encryption; sensitive payloads are additionally sealed by `VaultCrypto` where the vault is in use.
struct ProtectedFileStore {
    let directory: URL
    var fileManager: FileManager = .default

    /// Creates the directory (and parents) with complete protection and backup exclusion. Idempotent.
    func prepare() throws {
        var dir = directory
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true,
                                        attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        // Re-apply in case the directory pre-existed with weaker attributes.
        try fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dir.path)
    }

    func url(_ name: String) -> URL { directory.appendingPathComponent(name, isDirectory: false) }

    /// Atomic write. Fails (throws) rather than falling back to weaker protection.
    func write(_ data: Data, name: String) throws {
        try prepare()
        var target = url(name)
        try data.write(to: target, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try target.setResourceValues(values)
    }

    /// nil when the file doesn't exist. Any other failure (including "protected data unavailable") throws.
    func read(_ name: String) throws -> Data? {
        let u = url(name)
        guard fileManager.fileExists(atPath: u.path) else { return nil }
        return try Data(contentsOf: u)
    }

    func exists(_ name: String) -> Bool { fileManager.fileExists(atPath: url(name).path) }
    func remove(_ name: String) throws { if exists(name) { try fileManager.removeItem(at: url(name)) } }
    func list() throws -> [String] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(atPath: directory.path).sorted()
    }
    /// Renames a file next to itself (never deletes). Returns the new name.
    @discardableResult
    func setAside(_ name: String, suffix: String) throws -> String {
        let new = "\(name).\(suffix)"
        try fileManager.moveItem(at: url(name), to: url(new))
        return new
    }

    /// The Data Protection class actually recorded on a file, for audits and tests. The simulator may report nil.
    func protection(of name: String) -> FileProtectionType? {
        (try? fileManager.attributesOfItem(atPath: url(name).path))?[.protectionKey] as? FileProtectionType
    }
    func isExcludedFromBackup(_ name: String) -> Bool {
        (try? url(name).resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup ?? false
    }

    static func appSupport(_ subdirectory: String) -> ProtectedFileStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ProtectedFileStore(directory: base.appendingPathComponent(subdirectory, isDirectory: true))
    }
}
