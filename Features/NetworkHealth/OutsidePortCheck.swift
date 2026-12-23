import Foundation
import Network

/// Asks an outside service whether Torrentia's port can be reached from the internet, over
/// IPv4 and IPv6 separately. It runs only when the user presses the button: the request
/// tells the service this Mac's public address and port, and nothing else.
///
/// The service is Transmission's public port checker, which answers "1" (open) or "0"
/// (closed) for GET /<port>.
enum OutsidePortCheck {
    static let host = "portcheck.transmissionbt.com"

    enum Family: String, CaseIterable, Sendable { case ipv4 = "IPv4", ipv6 = "IPv6" }

    enum Outcome: Equatable, Sendable {
        case open, closed
        /// The Mac has no route for this family, or the service couldn't be reached.
        case unavailable(String)
    }

    static func check(port: Int, family: Family, timeout: TimeInterval = 15) async -> Outcome {
        guard (1...65535).contains(port) else { return .unavailable(String(localized: "No port is open yet.")) }
        let tls = NWProtocolTLS.Options()
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout)
        let parameters = NWParameters(tls: tls, tcp: tcp)
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = family == .ipv4 ? .v4 : .v6
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 443, using: parameters)
        let request = "GET /\(port) HTTP/1.1\r\nHost: \(host)\r\nUser-Agent: Torrentia\r\nAccept: text/plain\r\nConnection: close\r\n\r\n"
        let box = ResponseBox()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                box.setContinuation(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connection.send(content: Data(request.utf8), completion: .contentProcessed { error in
                            if let error { box.finish(.unavailable(error.localizedDescription)); connection.cancel() }
                        })
                        receive(on: connection, box: box)
                    case .waiting(let error), .failed(let error):
                        box.finish(.unavailable(error.localizedDescription))
                        connection.cancel()
                    default: break
                    }
                }
                connection.start(queue: .global(qos: .userInitiated))
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    box.finish(.unavailable(String(localized: "The check timed out.")))
                    connection.cancel()
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func receive(on connection: NWConnection, box: ResponseBox) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, isComplete, error in
            if let data { box.append(data) }
            if isComplete || error != nil || box.byteCount > 64 * 1024 {
                box.finish(parse(box.data))
                connection.cancel()
            } else {
                receive(on: connection, box: box)
            }
        }
    }

    /// Reads "1" or "0" from the body of an HTTP 200 response.
    static func parse(_ data: Data) -> Outcome {
        guard let text = String(data: data, encoding: .utf8),
              let headerEnd = text.range(of: "\r\n\r\n") else { return .unavailable(String(localized: "The service gave no answer.")) }
        let statusLine = text[..<headerEnd.lowerBound].split(separator: "\r\n").first ?? ""
        guard statusLine.contains(" 200") else { return .unavailable(String(localized: "The service answered: \(statusLine)")) }
        var body = String(text[headerEnd.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        // A chunked reply wraps the body as "<size>\r\n<body>\r\n0".
        if text.lowercased().contains("transfer-encoding: chunked") {
            let lines = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            body = lines.count >= 2 ? lines[1] : body
        }
        switch body {
        case "1": return .open
        case "0": return .closed
        default: return .unavailable(String(localized: "The service gave an answer Torrentia didn’t understand."))
        }
    }

    /// Collects the response and resumes the caller exactly once.
    private final class ResponseBox: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var continuation: CheckedContinuation<Outcome, Never>?
        private var done = false

        func setContinuation(_ c: CheckedContinuation<Outcome, Never>) { lock.withLock { continuation = c } }
        func append(_ d: Data) { lock.withLock { buffer.append(d) } }
        var data: Data { lock.withLock { buffer } }
        var byteCount: Int { lock.withLock { buffer.count } }

        func finish(_ outcome: Outcome) {
            let c: CheckedContinuation<Outcome, Never>? = lock.withLock {
                guard !done else { return nil }
                done = true
                defer { continuation = nil }
                return continuation
            }
            c?.resume(returning: outcome)
        }
    }
}
