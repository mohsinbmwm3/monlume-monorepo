import XCTest
@testable import MonLume

private final class BundleToken {}

/// API example responses from the backend (copied into contracts/api-examples). Loaded from the test bundle's
/// "api-examples" folder reference, or straight from the repository when run from Xcode with a different layout.
enum Fixture {
    static func data(_ name: String, file: StaticString = #filePath) throws -> Data {
        let bundle = Bundle(for: BundleToken.self)
        if let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "api-examples")
            ?? bundle.url(forResource: name, withExtension: "json") {
            return try Data(contentsOf: url)
        }
        var root = URL(fileURLWithPath: "\(file)")
        for _ in 0..<4 { root = root.deletingLastPathComponent() }            // Fixtures.swift, Networking, MonLumeTests, ios
        return try Data(contentsOf: root.appendingPathComponent("contracts/api-examples/\(name).json"))
    }

    static func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: try data(name))
    }

    /// The fixture as a mutable JSON object, for tests that tamper with one field.
    static func object(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: try data(name)) as? [String: Any])
    }

    static func bytes(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
