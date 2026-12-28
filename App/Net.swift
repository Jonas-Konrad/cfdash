// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Network

/// Network requests. The bike's Wi-Fi has no internet: iOS then usually switches to mobile data
/// by itself. If that fails, the same request goes explicitly over the cellular network.
enum Net {
    struct Reply { var data: Data; var status: Int; var location: String? }
    enum Failure: Error { case offline, badReply }

    static let agent = "CFDash/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0") (iPhone)"
    /// Set while the iPhone is on the bike's Wi-Fi.
    static var onBike: Bool {
        get { lock.withLock { bike } }
        set { lock.withLock { bike = newValue; if !newValue { preferCellular = .distantPast } } }
    }
    private static let lock = NSLock()
    private static var bike = false
    private static var preferCellular = Date.distantPast

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                        newRequest: URLRequest) async -> URLRequest? { nil }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        c.httpMaximumConnectionsPerHost = 4
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    static func fetch(_ request: URLRequest, follow: Bool = true) async throws -> Reply {
        var r = request
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        let (forced, bike) = lock.withLock { (preferCellular > Date(), self.bike) }
        if !forced {
            r.timeoutInterval = bike ? 7 : 20
            do {
                let (data, response) = try await session.data(for: r, delegate: follow ? nil : NoRedirect())
                let h = response as? HTTPURLResponse
                return Reply(data: data, status: h?.statusCode ?? 0, location: h?.value(forHTTPHeaderField: "Location"))
            } catch {
                guard bike, !Task.isCancelled else { throw error }
            }
        }
        let reply = try await Cellular.fetch(r)
        lock.withLock { preferCellular = Date().addingTimeInterval(300) }
        if follow, (300..<400).contains(reply.status), let l = reply.location, let u = URL(string: l, relativeTo: r.url) {
            return try await Cellular.fetch(URLRequest(url: u))
        }
        return reply
    }

    static func get(_ url: String) async throws -> Data {
        guard let u = URL(string: url) else { throw Failure.badReply }
        let r = try await fetch(URLRequest(url: u))
        guard r.status == 200 else { throw Failure.badReply }
        return r.data
    }

    static func post(_ url: String, json: [String: Any]) async throws -> Data {
        guard let u = URL(string: url) else { throw Failure.badReply }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: json)
        let r = try await fetch(req)
        guard r.status == 200 else { throw Failure.badReply }
        return r.data
    }
}

/// Small HTTPS request pinned to mobile data. URLSession cannot enforce that.
private enum Cellular {
    static func fetch(_ r: URLRequest) async throws -> Net.Reply {
        guard let url = r.url, url.scheme == "https", let host = url.host else { throw Net.Failure.badReply }
        let p = NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options())
        p.requiredInterfaceType = .cellular
        let c = NWConnection(host: .init(host), port: .init(rawValue: UInt16(url.port ?? 443)) ?? 443, using: p)
        let once = Once()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<Net.Reply, Error>) in
                func finish(_ result: Result<Net.Reply, Error>) {
                    guard once.take() else { return }
                    c.cancel()
                    k.resume(with: result)
                }
                let queue = DispatchQueue(label: "cfdash.cellular")
                c.stateUpdateHandler = { s in
                    switch s {
                    case .ready:
                        c.send(content: head(r, url, host) + (r.httpBody ?? Data()), completion: .contentProcessed { e in
                            if let e { finish(.failure(e)) }
                        })
                        receive(c, Data()) { finish($0) }
                    case .failed(let e): finish(.failure(e))
                    case .cancelled: finish(.failure(CancellationError()))
                    default: break
                    }
                }
                queue.asyncAfter(deadline: .now() + 20) { finish(.failure(Net.Failure.offline)) }
                c.start(queue: queue)
            }
        } onCancel: { c.cancel() }
    }

    private static func head(_ r: URLRequest, _ url: URL, _ host: String) -> Data {
        var path = url.path(percentEncoded: true)
        if path.isEmpty { path = "/" }
        if let q = url.query(percentEncoded: true) { path += "?" + q }
        var h = "\(r.httpMethod ?? "GET") \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\nAccept: */*\r\nAccept-Encoding: identity\r\n"
        for (k, v) in r.allHTTPHeaderFields ?? [:] { h += "\(k): \(v)\r\n" }
        if let b = r.httpBody { h += "Content-Length: \(b.count)\r\n" } else if r.httpMethod != nil, r.httpMethod != "GET" { h += "Content-Length: 0\r\n" }
        return Data((h + "\r\n").utf8)
    }

    private static func receive(_ c: NWConnection, _ got: Data, _ done: @escaping (Result<Net.Reply, Error>) -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { data, _, end, error in
            let all = got + (data ?? Data())
            if let reply = HTTPReply.parse(all, ended: end || error != nil) { return done(.success(reply)) }
            if end || error != nil || all.count > 30_000_000 { return done(.failure(error ?? Net.Failure.badReply)) }
            receive(c, all, done)
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func take() -> Bool { lock.withLock { defer { used = true }; return !used } }
    }
}

enum HTTPReply {
    static func parse(_ d: Data, ended: Bool) -> Net.Reply? {
        guard let split = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: d[d.startIndex..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let status = Int(lines[0].split(separator: " ").dropFirst().first ?? "") ?? 0
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let body = d[split.upperBound...]
        func reply(_ b: Data) -> Net.Reply { Net.Reply(data: b, status: status, location: headers["location"]) }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true { return unchunk(body).map(reply) }
        if let n = headers["content-length"].flatMap({ Int($0) }) { return body.count >= n ? reply(Data(body.prefix(n))) : nil }
        return ended || status == 204 || status == 304 ? reply(Data(body)) : nil
    }

    private static func unchunk(_ body: Data) -> Data? {
        var out = Data(), rest = body[...]
        let line = Data("\r\n".utf8)
        while let r = rest.range(of: line) {
            let hex = String(decoding: rest[rest.startIndex..<r.lowerBound], as: UTF8.self).components(separatedBy: ";")[0]
            guard let n = Int(hex.trimmingCharacters(in: .whitespaces), radix: 16) else { return nil }
            if n == 0 { return out }
            guard rest.endIndex - r.upperBound >= n + 2 else { return nil }
            out.append(rest[r.upperBound..<(r.upperBound + n)])
            rest = rest[(r.upperBound + n + 2)...]
        }
        return nil
    }
}
