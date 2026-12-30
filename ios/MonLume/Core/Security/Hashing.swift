import Foundation
import CryptoKit

enum Hashing {
    /// Lower-case hex SHA-256. Used for integrity digests and filenames, never as a key derivation.
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func sha256Hex(_ string: String) -> String { sha256Hex(Data(string.utf8)) }
}
