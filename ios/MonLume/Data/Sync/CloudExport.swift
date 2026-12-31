import Foundation

/// Everything the server holds for the account, as one readable JSON document. Amounts stay exact minor-unit strings.
struct CloudExport: Encodable, Equatable {
    var format = "monlume-cloud-export-v1"
    var manifest: ExportManifestDTO
    var records: [ExportRecordDTO]

    func json() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }
}

/// Export files are plaintext, so they live in the temporary directory with Data Protection only until the screen that made them closes.
enum ExportFile {
    static func write(_ data: Data, prefix: String, directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = directory.appendingPathComponent("\(prefix)-\(UUID().uuidString).json")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
    static let prefixes = ["monlume-export-", "monlume-cloud-export-"]
    /// Removes exports left behind when the app was closed or killed before the screen could.
    static func sweep(directory: URL = FileManager.default.temporaryDirectory) {
        for n in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where n.hasSuffix(".json") && prefixes.contains(where: n.hasPrefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(n))
        }
    }
    static func discard(_ url: URL?) { if let url { try? FileManager.default.removeItem(at: url) } }
}
