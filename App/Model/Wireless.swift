import Foundation

/// Talks to the companion service. Safe to use from anywhere.
struct Wireless: Sendable {
    var host: String
    var pass: Pass?         // without one only health and pairing answer

    static let defaultHost = Bundle.main.object(forInfoDictionaryKey: "PiHost") as? String ?? "pi5.your-tailnet.ts.net:8446"  // Settings.xcconfig
    /// Cookies, caches and credentials of other apps have no business here.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.waitsForConnectivity = false
        c.timeoutIntervalForRequest = 8
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }()

    enum Item: Sendable { case snapshot(Snapshot), event(PiEvent), receipt(Receipt), beat }

    private func request(_ method: String, _ path: String, query: [String: String] = [:], body: Data? = nil) throws -> URLRequest {
        guard var parts = URLComponents(string: "https://\(host)"), parts.user == nil else { throw Trouble.odd("That address does not look right") }
        parts.path = path
        if !query.isEmpty { parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw Trouble.odd("That address does not look right") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let pass { r.setValue("Bearer \(pass.token)", forHTTPHeaderField: "Authorization") }
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        guard let code = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) else { return }
        if let r = try? JSONDecoder().decode(Refusal.self, from: data) { throw Trouble.refused(code: r.error.code, message: r.error.message) }
        throw Trouble.http(code)
    }

    @concurrent func data(_ path: String, query: [String: String] = [:], patience: Double = 8) async throws -> Data {
        var r = try request("GET", path, query: query)
        r.timeoutInterval = patience
        let (data, response) = try await Self.session.data(for: r)
        try check(response, data)
        return data
    }
    @concurrent func get<T: Decodable & Sendable>(_ path: String, query: [String: String] = [:], patience: Double = 8) async throws -> T {
        try JSONDecoder().decode(T.self, from: await data(path, query: query, patience: patience))
    }
    @concurrent func send<T: Decodable & Sendable>(_ method: String, _ path: String, body: Data? = nil) async throws -> T {
        let (data, response) = try await Self.session.data(for: request(method, path, body: body))
        try check(response, data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Signs one command for this boot of the Pi and sends it once. `id` makes sure the Pi never runs it twice.
    @concurrent func order(_ id: String, _ action: String, target: String? = nil, params: [String: String] = [:], boot: String, at: Double, level: Signer.Level = .control, reason: String = "") async throws -> Receipt {
        guard let pass else { throw Trouble.notPaired }
        struct Order: Encodable { var id: String, action: String, target: JSON, params: [String: String], bootId: String, issuedAt: Double, signature: String }
        let at = (at * 1000).rounded() / 1000, sorted = JSONEncoder(); sorted.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = ["pi5-companion/1", pass.client, id, action, target ?? "", String(decoding: try sorted.encode(params), as: UTF8.self), boot, String(format: "%.3f", at)].joined(separator: "\n")
        let signature = try await Signer.sign(text, level, for: pass.node, reason: reason)
        return try await send("POST", "/v1/actions", body: JSONEncoder().encode(Order(id: id, action: action, target: target.map(JSON.text) ?? JSON.none, params: params, bootId: boot, issuedAt: at, signature: signature.base64EncodedString())))
    }

    /// Server sent events. `lines` leaves out empty lines, so an event is complete when its data line arrives.
    func stream() -> AsyncThrowingStream<Item, Error> {
        AsyncThrowingStream { out in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    var r = try request("GET", "/v1/stream")
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    r.timeoutInterval = 25
                    let (bytes, response) = try await Self.session.bytes(for: r)
                    if (response as? HTTPURLResponse)?.statusCode != 200 {
                        var body = Data()
                        for try await b in bytes where body.count < 4096 { body.append(b) }
                        try check(response, body)
                    }
                    var kind = ""
                    let decoder = JSONDecoder()
                    for try await line in bytes.lines {
                        if line.hasPrefix("event:") { kind = line.dropFirst(6).trimmingCharacters(in: .whitespaces) }
                        else if line.hasPrefix("data:") {
                            let data = Data(line.dropFirst(5).utf8)
                            switch kind {
                            case "snapshot": out.yield(.snapshot(try decoder.decode(Snapshot.self, from: data)))
                            case "event": out.yield(.event(try decoder.decode(PiEvent.self, from: data)))
                            case "receipt": out.yield(.receipt(try decoder.decode(Receipt.self, from: data)))
                            default: break
                            }
                        } else { out.yield(.beat) }
                    }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}
