import Foundation

/// Incremental, deliberately strict HTTP/1.1 request parser.
///
/// It accepts exactly what the web UI sends and refuses the ambiguous constructs behind
/// request-smuggling and resource-exhaustion bugs: chunked bodies, duplicate framing
/// headers, obsolete line folding, oversized heads and bodies.
struct HTTPRequestParser: Sendable {
    struct Limits: Sendable {
        var requestLine = 8 * 1024
        var headerBytes = 16 * 1024
        var headerCount = 64
        var body = 4 * 1024 * 1024
    }

    enum Outcome: Equatable {
        case needMoreData
        case complete(HTTPRequest)
        case failure(status: Int, message: String)
    }

    let limits: Limits
    private var buffer = Data()
    private var head: (request: HTTPRequest, bodyLength: Int)?

    init(limits: Limits = Limits()) {
        self.limits = limits
    }

    /// Feeds bytes from the socket and reports whether a full request is available.
    mutating func append(_ data: Data) -> Outcome {
        buffer.append(data)
        if head == nil {
            let terminator = Data("\r\n\r\n".utf8)
            guard let range = buffer.range(of: terminator) else {
                if let lineEnd = buffer.range(of: Data("\r\n".utf8)) {
                    if lineEnd.lowerBound - buffer.startIndex > limits.requestLine {
                        return .failure(status: 414, message: "Request line too long.")
                    }
                    if buffer.endIndex - lineEnd.upperBound > limits.headerBytes {
                        return .failure(status: 431, message: "Request headers too large.")
                    }
                } else if buffer.count > limits.requestLine {
                    return .failure(status: 414, message: "Request line too long.")
                }
                if buffer.count > limits.requestLine + limits.headerBytes {
                    return .failure(status: 431, message: "Request headers too large.")
                }
                return .needMoreData
            }
            let headData = buffer[buffer.startIndex..<range.lowerBound]
            switch parseHead(Data(headData)) {
            case .success(let parsed):
                head = parsed
                buffer = Data(buffer[range.upperBound...])
            case .failure(let failure):
                return .failure(status: failure.status, message: failure.message)
            }
        }
        guard let (request, length) = head else { return .needMoreData }
        if buffer.count < length { return .needMoreData }
        // Anything after the declared body would be a pipelined or smuggled request.
        if buffer.count > length { return .failure(status: 400, message: "Unexpected data after the request body.") }
        var complete = request
        complete.body = buffer
        return .complete(complete)
    }

    struct Failure: Error {
        var status: Int
        var message: String
    }

    private func parseHead(_ data: Data) -> Result<(request: HTTPRequest, bodyLength: Int), Failure> {
        guard !data.contains(0) else { return .failure(Failure(status: 400, message: "Malformed request.")) }
        guard let text = String(data: data, encoding: .utf8) else {
            return .failure(Failure(status: 400, message: "Request head must be UTF-8."))
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, requestLine.utf8.count <= limits.requestLine else {
            return .failure(Failure(status: 414, message: "Request line too long."))
        }
        let headerLines = lines.dropFirst()
        guard data.count - requestLine.utf8.count <= limits.headerBytes + 2 else {
            return .failure(Failure(status: 431, message: "Request headers too large."))
        }
        guard headerLines.count <= limits.headerCount else {
            return .failure(Failure(status: 431, message: "Too many request headers."))
        }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return .failure(Failure(status: 400, message: "Malformed request line.")) }
        let method = String(parts[0])
        let target = String(parts[1])
        let version = String(parts[2])
        guard !method.isEmpty, method.allSatisfy(Self.isTokenCharacter) else {
            return .failure(Failure(status: 400, message: "Malformed method."))
        }
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            return .failure(Failure(status: 505, message: "Unsupported HTTP version."))
        }
        // Origin-form only: absolute-form and authority-form are proxy features.
        guard target.hasPrefix("/"), target.allSatisfy({ $0.isASCII && !$0.isWhitespace && $0.asciiValue.map { $0 > 0x20 && $0 < 0x7F } == true })
        else { return .failure(Failure(status: 400, message: "Malformed request target.")) }

        var headers: [(name: String, value: String)] = []
        for line in headerLines {
            if line.first == " " || line.first == "\t" {
                return .failure(Failure(status: 400, message: "Folded headers are not supported."))
            }
            guard let colon = line.firstIndex(of: ":") else {
                return .failure(Failure(status: 400, message: "Malformed header."))
            }
            let name = String(line[..<colon])
            guard !name.isEmpty, name.allSatisfy(Self.isTokenCharacter) else {
                return .failure(Failure(status: 400, message: "Malformed header name."))
            }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard !value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else {
                return .failure(Failure(status: 400, message: "Malformed header value."))
            }
            headers.append((name.lowercased(), value))
        }

        func count(_ name: String) -> Int { headers.filter { $0.name == name }.count }
        guard count("host") <= 1 else { return .failure(Failure(status: 400, message: "Duplicate Host header.")) }
        guard count("content-length") <= 1 else {
            return .failure(Failure(status: 400, message: "Duplicate Content-Length header."))
        }
        if count("transfer-encoding") > 0 {
            return .failure(Failure(status: 501, message: "Transfer-Encoding is not supported; send Content-Length."))
        }

        var bodyLength = 0
        if let rawLength = headers.first(where: { $0.name == "content-length" })?.value {
            guard !rawLength.isEmpty, rawLength.count <= 10, rawLength.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let length = Int(rawLength) else {
                return .failure(Failure(status: 400, message: "Malformed Content-Length."))
            }
            guard length <= limits.body else { return .failure(Failure(status: 413, message: "Request body too large.")) }
            bodyLength = length
        } else if method == "POST" || method == "PUT" || method == "PATCH" {
            return .failure(Failure(status: 411, message: "Content-Length is required."))
        }

        return .success((HTTPRequest(method: method, target: target, version: version, headers: headers), bodyLength))
    }

    private static func isTokenCharacter(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue else { return false }
        switch ascii {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"):
            return true
        default:
            return "!#$%&'*+-.^_`|~".contains(character)
        }
    }
}
