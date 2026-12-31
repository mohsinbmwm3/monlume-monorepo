import Foundation

enum GmailError: Error, Equatable {
    case reconnect, offline, busy, notEnabled, tooLarge, unavailable
    var userMessage: String {
        switch self {
        case .reconnect: "Gmail access has ended. Connect again to continue."
        case .offline: "You're offline. Try again when you're connected."
        case .busy: "Gmail is limiting requests. Wait a minute and try again."
        case .notEnabled: "Gmail access isn't enabled for this Google project."
        case .tooLarge: "This attachment is too large."
        case .unavailable: "Gmail didn't answer as expected. Try again."
        }
    }
}

/// What MonLume asks Gmail about a message: who sent it, when, its subject, and what is attached. The text of a message is never requested.
struct GmailMessage: Equatable {
    struct Attachment: Equatable { var partID: String, id: String, filename: String, mimeType: String, size: Int }
    var id: String
    var date: Date
    var from: String
    var subject: String
    /// Google's own verdict on whether the sender's domain is genuine.
    var senderVerified: Bool
    var attachments: [Attachment]
}

protocol GmailReading {
    func address() async throws -> String
    func search(_ query: String, limit: Int) async throws -> (ids: [String], hasMore: Bool)
    func message(_ id: String) async throws -> GmailMessage
    func attachment(_ a: GmailMessage.Attachment, of messageID: String, maxBytes: Int) async throws -> Data
}

/// Read-only Gmail REST client. It has one fixed host and only GET requests, and nothing it receives is written to disk or logged.
struct GmailClient: GmailReading {
    let transport: HTTPTransport
    let tokens: TokenSource
    var sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    static let attempts = 4

    func address() async throws -> String {
        struct R: Decodable { var emailAddress: String }
        return try await get("profile", ["fields": "emailAddress"], as: R.self).emailAddress
    }

    func search(_ query: String, limit: Int) async throws -> (ids: [String], hasMore: Bool) {
        struct R: Decodable { struct M: Decodable { var id: String }; var messages: [M]?; var nextPageToken: String? }
        var ids: [String] = [], page: String?
        repeat {
            var q = ["q": query, "maxResults": String(min(100, limit - ids.count)), "fields": "messages/id,nextPageToken"]
            if let page { q["pageToken"] = page }
            let r = try await get("messages", q, as: R.self)
            ids += (r.messages ?? []).map(\.id).filter { !ids.contains($0) }
            guard r.nextPageToken != page else { page = nil; break }
            page = r.nextPageToken
        } while page != nil && ids.count < limit
        return (ids, page != nil)
    }

    func message(_ id: String) async throws -> GmailMessage {
        // Names every field wanted, so message text never leaves Google. Parts nest: a forwarded message sits inside another.
        let part = "partId,mimeType,filename,body(attachmentId,size)"
        let nested = (0..<4).reduce("parts(\(part))") { inner, _ in "parts(\(part),\(inner))" }
        let r = try await get("messages/\(try Self.path(id))", ["format": "full", "fields": "id,internalDate,payload(\(part),headers,\(nested))"], as: Raw.self)
        guard let ms = Double(r.internalDate) else { throw GmailError.unavailable }
        func header(_ n: String) -> String { r.payload.headers?.first { $0.name.lowercased() == n }?.value ?? "" }
        // Only Google's own result counts. It is the first one: a sender can add others, but they end up below it.
        let verdict = header("authentication-results").lowercased()
        return GmailMessage(id: r.id, date: Date(timeIntervalSince1970: ms / 1000), from: header("from"), subject: header("subject"),
                            senderVerified: verdict.hasPrefix("mx.google.com") && verdict.contains("dmarc=pass"), attachments: r.payload.attachments)
    }

    func attachment(_ a: GmailMessage.Attachment, of messageID: String, maxBytes: Int) async throws -> Data {
        guard a.size <= maxBytes else { throw GmailError.tooLarge }
        struct R: Decodable { var data: String }
        let r = try await get("messages/\(try Self.path(messageID))/attachments/\(try Self.path(a.id))", ["fields": "data"], as: R.self)
        var b64 = r.data.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "=", with: "")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        guard let d = Data(base64Encoded: b64), !d.isEmpty else { throw GmailError.unavailable }
        guard d.count <= maxBytes else { throw GmailError.tooLarge }
        return d
    }

    // MARK: Requests

    /// Ids come from Gmail's answers. They still can't be allowed to change the path.
    private static func path(_ id: String) throws -> String {
        guard !id.isEmpty, id.range(of: #"^[A-Za-z0-9_\-=]+$"#, options: .regularExpression) != nil else { throw GmailError.unavailable }
        return id
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String], as: T.Type) async throws -> T {
        var c = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/\(path)")!
        c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var refreshed = false
        for attempt in 1...Self.attempts {
            try Task.checkCancellation()
            let answer: (Data, HTTPURLResponse)
            do {
                guard let token = try await tokens.accessToken() else { throw GmailError.reconnect }
                var r = URLRequest(url: c.url!)
                r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                answer = try await transport.send(r)
            } catch let e as GmailError { throw e }
            catch is CancellationError { throw CancellationError() }
            catch let e as URLError where e.code == .cancelled { throw CancellationError() }
            catch let e as URLError where [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(e.code) { throw GmailError.offline }
            catch APIError.offline { throw GmailError.offline }
            catch {
                guard attempt < Self.attempts else { throw GmailError.unavailable }
                try await sleep(Self.delay(attempt, nil)); continue
            }
            let (data, http) = answer
            switch http.statusCode {
            case 200:
                guard let v = try? JSONDecoder().decode(T.self, from: data) else { throw GmailError.unavailable }
                return v
            case 401:
                guard !refreshed else { throw GmailError.reconnect }
                refreshed = true
                guard await tokens.refresh() else { throw GmailError.reconnect }
            case 403 where !Self.isRateLimit(data):
                throw Self.reason(data) == "accessNotConfigured" ? GmailError.notEnabled : GmailError.reconnect
            case 403, 429, 500...599:
                guard attempt < Self.attempts else { throw http.statusCode >= 500 ? GmailError.unavailable : GmailError.busy }
                try await sleep(Self.delay(attempt, http.value(forHTTPHeaderField: "Retry-After")))
            default: throw GmailError.unavailable
            }
        }
        throw GmailError.unavailable
    }

    private static func delay(_ attempt: Int, _ retryAfter: String?) -> TimeInterval { min(max(retryAfter.flatMap(Double.init) ?? 0, pow(2, Double(attempt - 1))), 30) }
    private static func reason(_ d: Data) -> String? {
        struct E: Decodable { struct Body: Decodable { struct Item: Decodable { var reason: String? }; var errors: [Item]? }; var error: Body }
        return (try? JSONDecoder().decode(E.self, from: d))?.error.errors?.first?.reason
    }
    private static func isRateLimit(_ d: Data) -> Bool { ["rateLimitExceeded", "userRateLimitExceeded", "dailyLimitExceeded"].contains(reason(d) ?? "") }

    private struct Raw: Decodable {
        struct Header: Decodable { var name: String, value: String }
        struct Body: Decodable { var attachmentId: String?, size: Int? }
        final class Part: Decodable {
            var partId: String?, mimeType: String?, filename: String?, headers: [Header]?, body: Body?, parts: [Part]?
            var attachments: [GmailMessage.Attachment] {
                var out: [GmailMessage.Attachment] = []
                if let id = body?.attachmentId, let f = filename, !f.isEmpty { out.append(.init(partID: partId ?? "", id: id, filename: f, mimeType: mimeType ?? "", size: body?.size ?? 0)) }
                return out + (parts ?? []).flatMap(\.attachments)
            }
        }
        var id: String, internalDate: String, payload: Part
    }
}
