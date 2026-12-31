import Foundation
import PDFKit

/// Turns a file the user chose into text. Works in memory: the file isn't copied, and its password is used once and dropped.
struct StatementFileReader {
    enum Failure: Error, Equatable {
        case passwordNeeded, wrongPassword, tooLarge, unsupported, unreadable, scanned
        var userMessage: String {
            switch self {
            case .passwordNeeded: "This statement is password-protected."
            case .wrongPassword: "That password didn't open the file."
            case .tooLarge: "This file is too large to be a statement."
            case .unsupported: "MonLume reads PDF and CSV files. Excel files need to be saved as CSV first."
            case .unreadable: "This file couldn't be opened. It may be damaged."
            case .scanned: "This PDF contains pictures, not text, so its transactions can't be read."
            }
        }
    }
    enum Content: Equatable { case text(StatementText), csv(String) }

    static let maxBytes = 25_000_000, maxPages = 200

    static func read(_ data: Data, password: String? = nil) throws -> Content {
        guard data.count <= maxBytes else { throw Failure.tooLarge }
        guard !data.isEmpty else { throw Failure.unreadable }
        if data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil { return .text(try pdf(data, password: password)) }
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) || data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { throw Failure.unsupported }        // xlsx and xls
        guard let text = decode(data) else { throw Failure.unsupported }
        return .csv(text)
    }

    private static func decode(_ data: Data) -> String? {
        let text: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { text = String(data: data, encoding: .utf16) }
        else { text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) }
        guard var t = text, !t.unicodeScalars.contains(where: { $0.value == 0 }) else { return nil }
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        return t
    }

    private static func pdf(_ data: Data, password: String?) throws -> StatementText {
        guard let doc = PDFDocument(data: data) else { throw Failure.unreadable }
        if doc.isLocked {
            guard let password else { throw Failure.passwordNeeded }
            guard doc.unlock(withPassword: password), !doc.isLocked else { throw Failure.wrongPassword }
        }
        guard doc.pageCount > 0 else { throw Failure.unreadable }
        guard doc.pageCount <= maxPages else { throw Failure.tooLarge }
        var lines: [StatementText.Line] = []
        for p in 0..<doc.pageCount { if let page = doc.page(at: p) { lines += Self.lines(page, number: p + 1) } }
        guard !lines.isEmpty else { throw Failure.scanned }
        return StatementText(lines: lines)
    }

    /// Rebuilds rows from positions. PDF text comes in drawing order, which for a table is often column by column.
    private static func lines(_ page: PDFPage, number: Int) -> [StatementText.Line] {
        guard let all = page.selection(for: page.bounds(for: .mediaBox)) else { return [] }
        struct Piece { var text: String, box: CGRect }
        var pieces: [Piece] = all.selectionsByLine().compactMap { s in
            guard let t = s.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return Piece(text: t, box: s.bounds(for: page))
        }
        pieces.sort { $0.box.midY > $1.box.midY }                 // PDF y grows upwards
        var rows: [[Piece]] = []
        for p in pieces {
            if let first = rows.last?.first, abs(first.box.midY - p.box.midY) < max(2, min(first.box.height, p.box.height) * 0.5) { rows[rows.count - 1].append(p) } else { rows.append([p]) }
        }
        return rows.enumerated().map { n, row in
            var cells: [StatementText.Cell] = []
            for p in row.sorted(by: { $0.box.minX < $1.box.minX }) {
                cells.append(.init(text: p.text.split(whereSeparator: \.isWhitespace).joined(separator: " "), minX: p.box.minX, maxX: p.box.maxX))
            }
            return StatementText.Line(page: number, number: n + 1, cells: cells)
        }
    }
}
