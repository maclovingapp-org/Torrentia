import Foundation
import Network

/// A tiny loopback HTTP/1.1 server for fixtures: a BitTorrent tracker (`/announce`,
/// `/scrape`), static files with Range support (web seeds, RSS feeds, blocklists, appcasts).
/// It exists only in the test bundle and binds to 127.0.0.1.
final class LocalHTTPServer: @unchecked Sendable {
    struct Peer: Hashable { var ip: [UInt8]; var port: UInt16; var peerID: Data; var left: Int64 }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "fixture.http")
    private let lock = NSLock()
    private var swarms: [Data: [Data: Peer]] = [:]      // info_hash → peer_id → peer
    private var files: [String: (data: Data, contentType: String)] = [:]
    private(set) var announceCount = 0
    let port: UInt16

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        var boundPort: UInt16 = 0
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { _ in }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        boundPort = listener.port?.rawValue ?? 0
        port = boundPort
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
    }

    deinit { listener.cancel() }

    func stop() { listener.cancel() }

    var baseURL: String { "http://127.0.0.1:\(port)" }
    var announceURL: String { "\(baseURL)/announce" }

    func serve(_ path: String, data: Data, contentType: String = "application/octet-stream") {
        lock.withLock { files[path] = (data, contentType) }
    }

    func peerCount(infoHash: Data) -> Int { lock.withLock { swarms[infoHash]?.count ?? 0 } }

    // MARK: Connection handling

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let response = self.respond(head: head, remote: connection.endpoint)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            if complete || error != nil { connection.cancel(); return }
            self.receive(connection, buffer: buffer)
        }
    }

    private func respond(head: String, remote: NWEndpoint) -> Data {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return Self.http(400, body: Data()) }
        let target = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        let query = target.contains("?") ? String(target.split(separator: "?", maxSplits: 1)[1]) : ""

        if path == "/announce" { return announce(query: query) }
        if path == "/scrape" { return scrape(query: query) }
        guard let file = lock.withLock({ files[path] }) else { return Self.http(404, body: Data("not found".utf8)) }
        if let range = headers["range"], range.hasPrefix("bytes=") {
            let spec = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            let start = Int(spec.first ?? "0") ?? 0
            let end = spec.count > 1 && !spec[1].isEmpty ? min(Int(spec[1]) ?? (file.data.count - 1), file.data.count - 1) : file.data.count - 1
            guard start <= end, start < file.data.count else { return Self.http(416, body: Data()) }
            let slice = file.data.subdata(in: start..<(end + 1))
            return Self.http(206, body: slice, contentType: file.contentType,
                             extra: ["Content-Range": "bytes \(start)-\(end)/\(file.data.count)", "Accept-Ranges": "bytes"])
        }
        return Self.http(200, body: file.data, contentType: file.contentType, extra: ["Accept-Ranges": "bytes"])
    }

    /// Percent-decodes into raw bytes (info_hash and peer_id are binary).
    static func decodeBinary(_ s: Substring) -> Data {
        var out = Data()
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "%", let a = s.index(i, offsetBy: 1, limitedBy: s.endIndex), let b = s.index(i, offsetBy: 2, limitedBy: s.endIndex),
               b < s.endIndex, let byte = UInt8(String(s[a...b]), radix: 16) {
                out.append(byte)
                i = s.index(after: b)
            } else {
                out.append(contentsOf: String(s[i]).utf8)
                i = s.index(after: i)
            }
        }
        return out
    }

    private func announce(query: String) -> Data {
        var params: [String: Substring] = [:]
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { params[String(kv[0])] = kv[1] }
        }
        guard let ih = params["info_hash"], let pid = params["peer_id"], let portText = params["port"],
              let port = UInt16(portText) else {
            return Self.http(200, body: Bencode.dict(["failure reason": .string(Data("missing parameters".utf8))]))
        }
        let infoHash = Self.decodeBinary(ih)
        let peerID = Self.decodeBinary(pid)
        let left = Int64(params["left"] ?? "0") ?? 0
        let event = params["event"].map(String.init) ?? ""
        let peers: [Peer] = lock.withLock {
            announceCount += 1
            var swarm = swarms[infoHash] ?? [:]
            if event == "stopped" { swarm.removeValue(forKey: peerID) }
            else { swarm[peerID] = Peer(ip: [127, 0, 0, 1], port: port, peerID: peerID, left: left) }
            swarms[infoHash] = swarm
            return swarm.values.filter { $0.peerID != peerID }
        }
        var compact = Data()
        for p in peers { compact.append(contentsOf: p.ip); compact.append(UInt8(p.port >> 8)); compact.append(UInt8(p.port & 0xFF)) }
        let complete = peers.filter { $0.left == 0 }.count
        let body = Bencode.dict([
            "interval": .int(5), "min interval": .int(1),
            "complete": .int(Int64(complete)), "incomplete": .int(Int64(peers.count - complete)),
            "peers": .string(compact),
        ])
        return Self.http(200, body: body, contentType: "text/plain")
    }

    private func scrape(query: String) -> Data {
        var entries: [String: Bencode.Value] = [:]
        for pair in query.split(separator: "&") where pair.hasPrefix("info_hash=") {
            let ih = Self.decodeBinary(pair.dropFirst("info_hash=".count))
            let swarm = lock.withLock { swarms[ih] ?? [:] }
            let complete = swarm.values.filter { $0.left == 0 }.count
            entries[String(decoding: ih, as: UTF8.self)] = .dict([
                "complete": .int(Int64(complete)), "incomplete": .int(Int64(swarm.count - complete)), "downloaded": .int(0),
            ])
        }
        return Self.http(200, body: Bencode.dict(["files": .dict(entries)]))
    }

    static func http(_ status: Int, body: Data, contentType: String = "text/plain", extra: [String: String] = [:]) -> Data {
        let reason = [200: "OK", 206: "Partial Content", 400: "Bad Request", 404: "Not Found", 416: "Range Not Satisfiable"][status] ?? "OK"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nContent-Type: \(contentType)\r\nConnection: close\r\n"
        for (k, v) in extra { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }
}

/// Minimal bencode writer for tracker responses.
enum Bencode {
    indirect enum Value {
        case int(Int64), string(Data), list([Value]), dict([String: Value])
    }

    static func encode(_ v: Value) -> Data {
        switch v {
        case .int(let i): return Data("i\(i)e".utf8)
        case .string(let d): return Data("\(d.count):".utf8) + d
        case .list(let l): return Data("l".utf8) + l.map(encode).reduce(Data(), +) + Data("e".utf8)
        case .dict(let d):
            var out = Data("d".utf8)
            for key in d.keys.sorted() {
                out += encode(.string(Data(key.utf8)))
                out += encode(d[key]!)
            }
            return out + Data("e".utf8)
        }
    }

    static func dict(_ d: [String: Value]) -> Data { encode(.dict(d)) }
}
