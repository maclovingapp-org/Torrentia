import Foundation
import Testing
@testable import TorrentiaRemote

@Suite("Remote HTTP parser")
struct HTTPRequestParserTests {
    private func parse(_ text: String, limits: HTTPRequestParser.Limits = .init()) -> HTTPRequestParser.Outcome {
        var parser = HTTPRequestParser(limits: limits)
        return parser.append(Data(text.utf8))
    }

    private func status(_ outcome: HTTPRequestParser.Outcome) -> Int? {
        if case .failure(let status, _) = outcome { return status }
        return nil
    }

    @Test func parsesSimpleGet() throws {
        let outcome = parse("GET /api/torrents?search=a+b HTTP/1.1\r\nHost: localhost:1\r\nX-Torrentia-Request: 1\r\n\r\n")
        guard case .complete(let request) = outcome else {
            Issue.record("Expected a complete request, got \(outcome)")
            return
        }
        #expect(request.method == "GET")
        #expect(request.rawPath == "/api/torrents")
        #expect(request.queryItems.first?.value == "a b")
        #expect(request.header("HOST") == "localhost:1")
        #expect(request.header("x-torrentia-request") == "1")
    }

    @Test func parsesIncrementally() {
        var parser = HTTPRequestParser()
        let text = "POST /api/login HTTP/1.1\r\nHost: localhost\r\nContent-Length: 13\r\n\r\n{\"password\":1}"
        let bytes = Array(text.utf8)
        var outcome = HTTPRequestParser.Outcome.needMoreData
        // Deliver one byte at a time; the final byte beyond Content-Length is not sent.
        for byte in bytes.prefix(bytes.count - 1) {
            outcome = parser.append(Data([byte]))
            if case .failure = outcome { break }
        }
        guard case .complete(let request) = outcome else {
            Issue.record("Expected a complete request, got \(outcome)")
            return
        }
        #expect(request.body == Data("{\"password\":1".utf8))
    }

    @Test func waitsForTheWholeBody() {
        var parser = HTTPRequestParser()
        #expect(parser.append(Data("POST /x HTTP/1.1\r\nHost: a\r\nContent-Length: 4\r\n\r\nab".utf8)) == .needMoreData)
        guard case .complete(let request) = parser.append(Data("cd".utf8)) else {
            Issue.record("Expected completion")
            return
        }
        #expect(request.body == Data("abcd".utf8))
    }

    @Test func readsCookies() throws {
        guard case .complete(let request) = parse("GET / HTTP/1.1\r\nHost: a\r\nCookie: a=1; torrentia_session=tok; b=2\r\n\r\n") else {
            Issue.record("Expected completion")
            return
        }
        #expect(request.cookie("torrentia_session") == "tok")
        #expect(request.cookie("missing") == nil)
    }

    @Test func rejectsChunkedBodies() {
        #expect(status(parse("POST /api/login HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n")) == 501)
        #expect(status(parse("POST /x HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n")) == 501)
    }

    @Test func rejectsDuplicateFramingHeaders() {
        #expect(status(parse("GET / HTTP/1.1\r\nHost: localhost\r\nHost: evil.com\r\n\r\n")) == 400)
        #expect(status(parse("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n")) == 400)
    }

    @Test func requiresContentLengthForPost() {
        #expect(status(parse("POST /api/login HTTP/1.1\r\nHost: a\r\n\r\n")) == 411)
    }

    @Test(arguments: ["+5", "-1", "5 5", "0x10", "", "99999999999"])
    func rejectsMalformedContentLength(_ value: String) {
        #expect(status(parse("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: \(value)\r\n\r\n")) == 400)
    }

    @Test func enforcesBodyLimit() {
        #expect(status(parse("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: \(4 * 1024 * 1024 + 1)\r\n\r\n")) == 413)
        let exact = parse("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: \(4 * 1024 * 1024)\r\n\r\n")
        #expect(exact == .needMoreData)
    }

    @Test func enforcesRequestLineLimit() {
        let longPath = "/" + String(repeating: "a", count: 9000)
        #expect(status(parse("GET \(longPath) HTTP/1.1\r\nHost: a\r\n\r\n")) == 414)
        // Also caught before the head terminator arrives.
        #expect(status(parse("GET \(longPath)")) == 414)
    }

    @Test func enforcesHeaderLimits() {
        let big = "X-Filler: " + String(repeating: "b", count: 17 * 1024)
        #expect(status(parse("GET / HTTP/1.1\r\nHost: a\r\n\(big)\r\n\r\n")) == 431)
        #expect(status(parse("GET / HTTP/1.1\r\nHost: a\r\n\(big)")) == 431)
        let many = (0..<70).map { "X-H\($0): v" }.joined(separator: "\r\n")
        #expect(status(parse("GET / HTTP/1.1\r\nHost: a\r\n\(many)\r\n\r\n")) == 431)
    }

    @Test func rejectsMalformedHeads() {
        #expect(status(parse("GET / HTTP/1.1\r\nHost: a\r\n folded\r\n\r\n")) == 400)
        #expect(status(parse("GET / HTTP/1.1\r\nHost a\r\n\r\n")) == 400)
        #expect(status(parse("GET / HTTP/1.1\r\nBad Name: a\r\n\r\n")) == 400)
        #expect(status(parse("GET http://evil.com/ HTTP/1.1\r\nHost: a\r\n\r\n")) == 400)
        #expect(status(parse("CONNECT localhost:443 HTTP/1.1\r\nHost: a\r\n\r\n")) == 400)
        #expect(status(parse("GET / HTTP/2.0\r\nHost: a\r\n\r\n")) == 505)
        #expect(status(parse("GET  / HTTP/1.1\r\nHost: a\r\n\r\n")) == 400)
        #expect(status(parse("GET /\u{7}x HTTP/1.1\r\nHost: a\r\n\r\n")) == 400)
        #expect(status(parse("GET / HTTP/1.1\r\nHost: a\u{0}b\r\n\r\n")) == 400)
    }

    @Test func rejectsPipelinedOrSmuggledTrailingData() {
        #expect(status(parse("GET / HTTP/1.1\r\nHost: a\r\n\r\nGET /admin HTTP/1.1\r\nHost: a\r\n\r\n")) == 400)
    }

    @Test func responseAlwaysCarriesSecurityHeadersAndClose() {
        let response = HTTPResponse(status: 200, headers: [("Content-Security-Policy", "none"), ("Connection", "keep-alive")],
                                    body: Data("hi".utf8))
        let text = String(decoding: response.serialized(), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(text.contains("Content-Security-Policy: \(HTTPResponse.contentSecurityPolicy)\r\n"))
        #expect(!text.contains("Content-Security-Policy: none"))
        #expect(text.contains("Connection: close\r\n"))
        #expect(!text.contains("keep-alive"))
        #expect(text.contains("Content-Length: 2\r\n"))
        #expect(text.hasSuffix("\r\n\r\nhi"))
    }

    @Test func responseHeadersCannotBeSplit() {
        let response = HTTPResponse(status: 200, headers: [("X-Test", "a\r\nSet-Cookie: evil=1")])
        let text = String(decoding: response.serialized(), as: UTF8.self)
        #expect(!text.contains("\r\nSet-Cookie"))
    }
}
