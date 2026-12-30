import Foundation
import CryptoKit

/// Authenticated encryption for vault records using Apple CryptoKit AES-256-GCM. No custom primitives.
///
/// Envelope (all integers big-endian):
///
///     "MLV"        3 bytes   magic
///     version      1 byte    envelope format version (1)
///     keyVersion   4 bytes   which data key sealed this record
///     schema       2 bytes   record payload schema version
///     revision     8 bytes   monotonically increasing per record
///     kindLen      1 byte    then `kind` (UTF-8, ≤ 64 bytes)
///     idLen        1 byte    then `recordID` (UTF-8, ≤ 128 bytes)
///     sealed       n bytes   CryptoKit combined box: 12-byte random nonce ‖ ciphertext ‖ 16-byte tag
///
/// The whole header plus the vault ID is authenticated as AES-GCM additional data, so a record cannot be moved to
/// another vault, record ID, kind, revision or key version, and a header cannot be edited, without failing
/// authentication. Header fields are readable without the key by design: they are the minimal metadata needed to
/// find, order and migrate records. Amounts, merchants and descriptions are only ever inside the sealed payload.
struct VaultRecordHeader: Equatable {
    var formatVersion: UInt8 = VaultEnvelope.currentFormat
    var keyVersion: UInt32
    var schemaVersion: UInt16
    var revision: UInt64
    var kind: String
    var recordID: String
}

enum VaultCryptoError: Error, Equatable {
    case badFormat
    case unsupportedVersion(UInt8)
    case tooLarge
    case authenticationFailed        // wrong key, tampered bytes/tag/header, or wrong vault/record context
    case invalidField                // oversized or non-UTF-8 header field
}

enum VaultEnvelope {
    static let magic: [UInt8] = [0x4D, 0x4C, 0x56]          // "MLV"
    static let currentFormat: UInt8 = 1
    static let maxPlaintextBytes = 16 * 1024 * 1024
    static let maxEnvelopeBytes = maxPlaintextBytes + 512
    static let maxKindBytes = 64
    static let maxIDBytes = 128
    static let nonceBytes = 12, tagBytes = 16
}

protocol VaultCrypto {
    /// Encrypts `plaintext`. The vault ID is bound into the authenticated data but not stored in the envelope.
    func seal(_ plaintext: Data, header: VaultRecordHeader, vaultID: String, key: SymmetricKey) throws -> Data
    /// Verifies and decrypts. Throws on any mismatch; never returns partial data.
    func open(_ envelope: Data, vaultID: String, key: SymmetricKey) throws -> (header: VaultRecordHeader, plaintext: Data)
    /// Reads the header without a key. The header is NOT trusted until `open` succeeds.
    func peekHeader(_ envelope: Data) throws -> VaultRecordHeader
}

struct AESGCMVaultCrypto: VaultCrypto {
    init() {}

    func seal(_ plaintext: Data, header: VaultRecordHeader, vaultID: String, key: SymmetricKey) throws -> Data {
        try sealInternal(plaintext, header: header, vaultID: vaultID, key: key, nonce: nil)
    }

    /// Test hook: a fixed nonce for cross-language known-answer tests. Production code never passes a nonce.
    func sealInternal(_ plaintext: Data, header: VaultRecordHeader, vaultID: String, key: SymmetricKey,
                      nonce: AES.GCM.Nonce?) throws -> Data {
        guard plaintext.count <= VaultEnvelope.maxPlaintextBytes else { throw VaultCryptoError.tooLarge }
        guard header.formatVersion == VaultEnvelope.currentFormat else { throw VaultCryptoError.unsupportedVersion(header.formatVersion) }
        let headerBytes = try Self.encodeHeader(header)
        let aad = Self.additionalData(headerBytes: headerBytes, vaultID: vaultID)
        let box: AES.GCM.SealedBox
        do { box = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad) }   // nil nonce → fresh random
        catch { throw VaultCryptoError.authenticationFailed }
        guard let combined = box.combined else { throw VaultCryptoError.badFormat }
        return headerBytes + combined
    }

    func peekHeader(_ envelope: Data) throws -> VaultRecordHeader { try Self.decodeHeader(envelope).header }

    func open(_ envelope: Data, vaultID: String, key: SymmetricKey) throws -> (header: VaultRecordHeader, plaintext: Data) {
        guard envelope.count <= VaultEnvelope.maxEnvelopeBytes else { throw VaultCryptoError.tooLarge }
        let (header, headerLength) = try Self.decodeHeader(envelope)
        let headerBytes = Data(envelope.prefix(headerLength))
        let sealed = envelope.dropFirst(headerLength)
        guard sealed.count >= VaultEnvelope.nonceBytes + VaultEnvelope.tagBytes else { throw VaultCryptoError.badFormat }
        let aad = Self.additionalData(headerBytes: headerBytes, vaultID: vaultID)
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            return (header, try AES.GCM.open(box, using: key, authenticating: aad))
        } catch {
            throw VaultCryptoError.authenticationFailed
        }
    }

    // MARK: Encoding

    static func encodeHeader(_ h: VaultRecordHeader) throws -> Data {
        let kind = Data(h.kind.utf8), id = Data(h.recordID.utf8)
        guard !kind.isEmpty, kind.count <= VaultEnvelope.maxKindBytes,
              !id.isEmpty, id.count <= VaultEnvelope.maxIDBytes else { throw VaultCryptoError.invalidField }
        var d = Data(VaultEnvelope.magic)
        d.append(h.formatVersion)
        d.append(be: h.keyVersion); d.append(be: h.schemaVersion); d.append(be: h.revision)
        d.append(UInt8(kind.count)); d.append(kind)
        d.append(UInt8(id.count)); d.append(id)
        return d
    }

    /// Bounded, strict parse. Returns the header and the number of header bytes consumed.
    static func decodeHeader(_ data: Data) throws -> (header: VaultRecordHeader, length: Int) {
        let b = [UInt8](data.prefix(4 + 4 + 2 + 8 + 1 + VaultEnvelope.maxKindBytes + 1 + VaultEnvelope.maxIDBytes))
        var i = 0
        func take(_ n: Int) throws -> ArraySlice<UInt8> {
            guard n >= 0, i + n <= b.count else { throw VaultCryptoError.badFormat }
            defer { i += n }
            return b[i..<(i + n)]
        }
        guard Array(try take(3)) == VaultEnvelope.magic else { throw VaultCryptoError.badFormat }
        let version = try take(1).first!
        guard version == VaultEnvelope.currentFormat else { throw VaultCryptoError.unsupportedVersion(version) }
        let keyVersion = UInt32(bigEndian: try take(4))
        let schema = UInt16(bigEndian: try take(2))
        let revision = UInt64(bigEndian: try take(8))
        let kindLen = Int(try take(1).first!)
        guard kindLen > 0, kindLen <= VaultEnvelope.maxKindBytes,
              let kind = String(bytes: try take(kindLen), encoding: .utf8) else { throw VaultCryptoError.invalidField }
        let idLen = Int(try take(1).first!)
        guard idLen > 0, idLen <= VaultEnvelope.maxIDBytes,
              let id = String(bytes: try take(idLen), encoding: .utf8) else { throw VaultCryptoError.invalidField }
        return (VaultRecordHeader(formatVersion: version, keyVersion: keyVersion, schemaVersion: schema,
                                  revision: revision, kind: kind, recordID: id), i)
    }

    /// Canonical, unambiguous AAD: a domain-separation label, the vault ID (length-prefixed), then the exact header bytes.
    static func additionalData(headerBytes: Data, vaultID: String) -> Data {
        var d = Data("MonLume.vault.aad.v1".utf8)
        let v = Data(vaultID.utf8)
        d.append(be: UInt32(v.count)); d.append(v)
        d.append(be: UInt32(headerBytes.count)); d.append(headerBytes)
        return d
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(be value: T) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

private extension FixedWidthInteger {
    /// Big-endian decode from a byte slice of exactly `bitWidth / 8` bytes.
    init(bigEndian bytes: ArraySlice<UInt8>) {
        self = bytes.reduce(0) { ($0 << 8) | Self(truncatingIfNeeded: $1) }
    }
}
