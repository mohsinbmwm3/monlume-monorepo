import Foundation
@testable import MonLume

/// A fictional mailbox behind the real HTTP client. Every request is checked for being a read of the one allowed host.
final class FakeGmail: HTTPTransport {
    struct Mail {
        var id: String, date: Date, from: String, subject: String, files: [(name: String, data: Data)]
        var verified = true, nested = false
    }
    var mails: [Mail] = []
    var pageSize = 100
    var before: ((URLRequest) async throws -> (Int, String)?)?      // a non-nil answer replaces the normal one
    private(set) var requests: [URLRequest] = []
    private var serial = 0

    var paths: [String] { requests.map { String($0.url!.path.dropFirst("/gmail/v1/users/me/".count)) } }
    func query(_ i: Int) -> [String: String] { Dictionary(uniqueKeysWithValues: (URLComponents(url: requests[i].url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) }
    var downloads: Int { paths.filter { $0.contains("/attachments/") }.count }

    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        precondition(r.url!.host == "gmail.googleapis.com" && r.url!.scheme == "https" && (r.httpMethod ?? "GET") == "GET" && r.httpBody == nil)
        requests.append(r)
        let i = requests.count - 1
        func answer(_ status: Int, _ body: Data) -> (Data, HTTPURLResponse) { (body, HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: nil)!) }
        if let (s, b) = try await before?(r) { return answer(s, Data(b.utf8)) }
        let parts = paths[i].split(separator: "/").map(String.init), q = query(i)
        func json(_ o: Any) throws -> (Data, HTTPURLResponse) { answer(200, try JSONSerialization.data(withJSONObject: o)) }
        if parts == ["profile"] { return try json(["emailAddress": "someone@example.test"]) }
        if parts == ["messages"] {
            let after = Double(q["q"]!.components(separatedBy: "after:")[1].split(separator: " ")[0])!
            let hits = mails.filter { $0.date.timeIntervalSince1970 >= after }, from = Int(q["pageToken"] ?? "0")!, to = min(from + min(pageSize, Int(q["maxResults"]!)!), hits.count)
            var o: [String: Any] = [:]
            if from < to { o["messages"] = hits[from..<to].map { ["id": $0.id] } }
            if to < hits.count { o["nextPageToken"] = String(to) }
            return try json(o)
        }
        guard let m = mails.first(where: { $0.id == parts[1] }) else { return answer(404, Data()) }
        if parts.count == 4 {
            // Attachment ids are different in every answer, as they are at Gmail.
            let n = Int(parts[3].split(separator: "_")[1])!
            return try json(["data": m.files[n].data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")])
        }
        serial += 1
        let files: [[String: Any]] = m.files.enumerated().map { n, f in ["partId": "\(n + 1)", "mimeType": f.name.hasSuffix(".csv") ? "text/csv" : "application/pdf", "filename": f.name, "body": ["attachmentId": "ATT\(serial)_\(n)", "size": f.data.count]] }
        let text: [String: Any] = ["partId": "0", "mimeType": "text/plain", "filename": "", "body": ["size": 12]]
        return try json(["id": m.id, "internalDate": String(Int(m.date.timeIntervalSince1970 * 1000)), "payload": [
            "partId": "", "mimeType": "multipart/mixed", "filename": "", "body": ["size": 0],
            "headers": [["name": "From", "value": m.from], ["name": "Subject", "value": m.subject],
                        ["name": "Authentication-Results", "value": m.verified ? "mx.google.com; dkim=pass; dmarc=pass (p=REJECT)" : "mx.google.com; dmarc=fail"],
                        ["name": "Authentication-Results", "value": "mx.google.com; dmarc=pass"]],         // added by the sender
            "parts": m.nested ? [text, ["partId": "9", "mimeType": "message/rfc822", "filename": "", "body": ["size": 0], "parts": files]] : [text] + files] as [String: Any]])
    }
}

extension StatementFixtures {
    /// HSBC statements that follow on from each other: each one opens with the last one's closing balance.
    static func hsbcMonth(_ month: Int, opening: Int, spend: Int, paid: Int, card: String = "9005") -> String {
        let names = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"], m = names[month - 1], p = names[month - 2]
        func f(_ n: Int) -> String { MoneyFormat.fullString(.rupees(Int64(n))).replacingOccurrences(of: "₹", with: "").trimmingCharacters(in: .whitespaces) + ".00" }
        return """
        HSBC Credit Card Statement
        Statement date  12 \(m) 2026
        Statement period  13 \(p) 2026 To 12 \(m) 2026
        XXXX XXXX XXXX \(card)
        Payment due date  28 \(m) 2026
        Opening balance  \(f(opening))
        Total payment due  \(f(opening + spend - paid))
        Minimum payment due  \(f(max((opening + spend - paid) / 20, 100)))
        Credit limit  1,00,000.00
        Available credit limit  \(f(100_000 - (opening + spend - paid)))
        20\(p)  PAYMENT THANK YOU  \(f(paid)) CR
        05\(m)  EXAMPLE BOOKS MUMBAI  \(f(spend))
        """
    }
}
