import CommonCrypto
import CryptoKit
import Foundation

/// Encrypts a backup with a passphrase, so it can be opened on another phone. The vault's own key can't do that: it never leaves the
/// device that made it.
///
/// Layout: "MLB1" | iterations (UInt32, big endian) | 16-byte salt | 12-byte nonce | ciphertext | 16-byte tag.
/// Everything before the nonce is authenticated, so changing any byte of the file makes it fail to open.
enum BackupCrypto {
    enum Failure: Error, Equatable { case notABackup, newerVersion, tooLarge, wrongPassphraseOrDamaged, weakPassphrase, keyDerivation }

    static let iterations: UInt32 = 600_000            // PBKDF2-HMAC-SHA256
    static let maxBytes = 64 * 1024 * 1024
    static let minimumPassphrase = 12
    private static let magic = Data("MLB".utf8), version = UInt8(ascii: "1"), headerLength = 24
    /// Limits on what a file may ask for: a hostile one can't pick a trivial work factor or freeze the app.
    private static let accepted: ClosedRange<UInt32> = 100_000...5_000_000

    static func seal(_ plain: Data, passphrase: String, iterations: UInt32 = iterations) throws -> Data {
        guard normalised(passphrase).count >= minimumPassphrase else { throw Failure.weakPassphrase }
        guard plain.count <= maxBytes - 1024 else { throw Failure.tooLarge }
        var salt = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt) == errSecSuccess else { throw Failure.keyDerivation }
        var header = magic; header.append(version)
        withUnsafeBytes(of: iterations.bigEndian) { header.append(contentsOf: $0) }
        header.append(contentsOf: salt)
        let box = try AES.GCM.seal(plain, using: key(passphrase, salt: Data(salt), iterations: iterations), authenticating: header)
        guard let combined = box.combined else { throw Failure.keyDerivation }
        return header + combined
    }

    static func open(_ file: Data, passphrase: String) throws -> Data {
        guard file.count <= maxBytes else { throw Failure.tooLarge }
        let file = Data(file)                          // zero-based indices
        guard file.count > headerLength + 28, file.prefix(3) == magic else { throw Failure.notABackup }
        guard file[3] == version else { throw Failure.newerVersion }
        let rounds = file[4..<8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard accepted.contains(rounds) else { throw Failure.notABackup }
        let header = file.prefix(headerLength)
        do {
            let box = try AES.GCM.SealedBox(combined: file.dropFirst(headerLength))
            return try AES.GCM.open(box, using: key(passphrase, salt: Data(header.suffix(16)), iterations: rounds), authenticating: header)
        } catch let f as Failure { throw f } catch { throw Failure.wrongPassphraseOrDamaged }
    }

    /// 24 characters without look-alikes, 120 bits.
    static func suggestedPassphrase() -> String {
        let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
        var rng = SystemRandomNumberGenerator()
        return (0..<6).map { _ in String((0..<4).map { _ in alphabet.randomElement(using: &rng)! }) }.joined(separator: "-")
    }

    /// The same passphrase typed on another keyboard gives the same bytes.
    private static func normalised(_ p: String) -> String { p.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCompatibilityMapping }

    private static func key(_ passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        var password = Array(normalised(passphrase).utf8).map { Int8(bitPattern: $0) }, out = [UInt8](repeating: 0, count: 32)
        defer { password.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }; out.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count, [UInt8](salt), salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &out, out.count)
        guard status == kCCSuccess else { throw Failure.keyDerivation }
        return SymmetricKey(data: out)
    }
}
