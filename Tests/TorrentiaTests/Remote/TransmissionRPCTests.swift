import Foundation
import Testing
@testable import TorrentiaDomain
@testable import TorrentiaRemote

/// Drives /transmission/rpc through the full request pipeline, as a Transmission app would.
private struct RPCHarness {
    let handler: RemoteRequestHandler
    let dataSource: MockRemoteDataSource
    let audit: RecordingAuditSink
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    static func make(enabled: Bool = true, transmissionOnly: Bool = false, username: String = "torrentia") async throws -> RPCHarness {
        var configuration = RemoteAccessConfiguration.enabledLoopback
        configuration.transmissionRPCEnabled = enabled
        configuration.transmissionUsername = username
        let credentials = RemoteCredentialManager(storage: InMemoryRemoteSecretStorage())
        try await credentials.setPassword(RemoteFixtures.password)
        let dataSource = MockRemoteDataSource()
        let audit = RecordingAuditSink()
        let policy = HostPolicy.make(configuration: configuration, port: PipelineHarness.port, usesTLS: false,
                                     localAddresses: [], hostNames: [])
        let handler = RemoteRequestHandler(configuration: configuration, hostPolicy: policy, credentials: credentials,
                                           dataSource: dataSource, audit: audit, transmissionOnly: transmissionOnly)
        return RPCHarness(handler: handler, dataSource: dataSource, audit: audit)
    }

    static func basic(_ user: String = "torrentia", _ password: String = RemoteFixtures.password) -> String {
        "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
    }

    func send(_ method: String = "POST", _ target: String = TransmissionRPC.path, body: String = "",
              headers: [String: String] = [:]) async -> HTTPResponse {
        var list: [(name: String, value: String)] = [("Host", PipelineHarness.host)]
        for (k, v) in headers { list.append((k, v)) }
        let request = HTTPRequest(method: method, target: target, headers: list, body: Data(body.utf8))
        return await handler.handle(request, context: RemoteRequestContext(remoteAddress: IPAddress("127.0.0.1")!, now: now))
    }

    /// Signs in, picks up the session id from the 409, then sends the call.
    func call(_ body: String, auth: String = RPCHarness.basic()) async -> HTTPResponse {
        let first = await send(body: body, headers: ["Authorization": auth])
        guard first.status == 409, let id = first.header(TransmissionRPC.sessionHeader) else { return first }
        return await send(body: body, headers: ["Authorization": auth, TransmissionRPC.sessionHeader: id])
    }
}

@Suite("Transmission remote protocol")
struct TransmissionRPCTests {
    @Test("No credentials: 401 with a Basic challenge")
    func challenge() async throws {
        let h = try await RPCHarness.make()
        let r = await h.send(body: #"{"method":"session-get"}"#)
        #expect(r.status == 401)
        #expect(r.header("WWW-Authenticate")?.hasPrefix("Basic") == true)
    }

    @Test("Wrong password or user name is refused and audited")
    func wrongPassword() async throws {
        let h = try await RPCHarness.make()
        #expect(await h.send(body: "{}", headers: ["Authorization": RPCHarness.basic("torrentia", "nope-nope-nope")]).status == 401)
        #expect(await h.send(body: "{}", headers: ["Authorization": RPCHarness.basic("admin")]).status == 401)
        #expect(await h.audit.contains(RemoteAuditEvent.Name.loginFailure))
    }

    @Test("Signed in without the session id: 409 hands it out")
    func sessionID() async throws {
        let h = try await RPCHarness.make()
        let r = await h.send(body: #"{"method":"session-get"}"#, headers: ["Authorization": RPCHarness.basic()])
        #expect(r.status == 409)
        #expect((r.header(TransmissionRPC.sessionHeader) ?? "").count >= 30)
        let wrong = await h.send(body: #"{"method":"session-get"}"#,
                                 headers: ["Authorization": RPCHarness.basic(), TransmissionRPC.sessionHeader: "guess"])
        #expect(wrong.status == 409)
    }

    @Test("session-get reports a Transmission 4.0 protocol and the session id")
    func sessionGet() async throws {
        let h = try await RPCHarness.make()
        let r = await h.call(#"{"method":"session-get","tag":5}"#)
        #expect(r.status == 200)
        let json = try #require(r.json)
        #expect(json["result"] as? String == "success")
        #expect(json["tag"] as? Int == 5)
        let args = try #require(json["arguments"] as? [String: Any])
        #expect(args["rpc-version"] as? Int == 17)
        #expect((args["version"] as? String)?.contains("Torrentia") == true)
        #expect((args["session-id"] as? String)?.isEmpty == false)
    }

    @Test("torrent-get maps states, ids and requested fields")
    func torrentGet() async throws {
        let h = try await RPCHarness.make()
        let r = await h.call(#"{"method":"torrent-get","arguments":{"fields":["id","name","status","percentDone","hashString","rateDownload"]}}"#)
        let torrents = try #require((r.json?["arguments"] as? [String: Any])?["torrents"] as? [[String: Any]])
        #expect(torrents.count == 3)
        let byName = Dictionary(uniqueKeysWithValues: torrents.map { ($0["name"] as! String, $0) })
        #expect(byName["Ubuntu 26.04 Desktop"]?["status"] as? Int == 4)
        #expect(byName["Big Buck Bunny"]?["status"] as? Int == 6)
        #expect(byName["Paused dataset"]?["status"] as? Int == 0)
        #expect(byName["Ubuntu 26.04 Desktop"]?["hashString"] as? String == RemoteFixtures.idA.rawValue)
        #expect(byName["Ubuntu 26.04 Desktop"]?["rateDownload"] as? Int == 3_000_000)
        #expect(Set(torrents.compactMap { $0["id"] as? Int }).count == 3)
        #expect(byName["Big Buck Bunny"]?["downloadDir"] == nil)
    }

    @Test("The table format puts field names first")
    func table() async throws {
        let h = try await RPCHarness.make()
        let r = await h.call(#"{"method":"torrent-get","arguments":{"fields":["id","name"],"format":"table"}}"#)
        let rows = try #require((r.json?["arguments"] as? [String: Any])?["torrents"] as? [[Any]])
        #expect(rows.first as? [String] == ["id", "name"])
        #expect(rows.count == 4)
    }

    @Test("torrent-start and torrent-stop reach the app by hash or numeric id")
    func startStop() async throws {
        let h = try await RPCHarness.make()
        _ = await h.call(#"{"method":"torrent-start","arguments":{"ids":["\#(RemoteFixtures.idA.rawValue)"]}}"#)
        let list = await h.call(#"{"method":"torrent-get","arguments":{"fields":["id","hashString"]}}"#)
        let torrents = try #require((list.json?["arguments"] as? [String: Any])?["torrents"] as? [[String: Any]])
        let idB = try #require(torrents.first { $0["hashString"] as? String == RemoteFixtures.idB.rawValue }?["id"] as? Int)
        _ = await h.call(#"{"method":"torrent-stop","arguments":{"ids":[\#(idB)]}}"#)
        let performed = await h.dataSource.performed
        #expect(performed.contains(.start([RemoteFixtures.idA])))
        #expect(performed.contains(.pause([RemoteFixtures.idB])))
        #expect(await h.audit.names().contains { $0.hasPrefix(RemoteAuditEvent.Name.commandPrefix) })
    }

    @Test("torrent-remove passes delete-local-data through")
    func remove() async throws {
        let h = try await RPCHarness.make()
        _ = await h.call(#"{"method":"torrent-remove","arguments":{"ids":["\#(RemoteFixtures.idB.rawValue)"],"delete-local-data":true}}"#)
        #expect(await h.dataSource.performed.contains(.remove([RemoteFixtures.idB], deleteData: true)))
    }

    @Test("JSON-RPC 2.0 requests use snake_case and echo the id")
    func jsonRPC2() async throws {
        let h = try await RPCHarness.make()
        let r = await h.call(#"{"jsonrpc":"2.0","method":"torrent_get","params":{"fields":["id","hash_string","percent_done"]},"id":7}"#)
        let json = try #require(r.json)
        #expect(json["jsonrpc"] as? String == "2.0")
        #expect(json["id"] as? Int == 7)
        let torrents = try #require((json["result"] as? [String: Any])?["torrents"] as? [[String: Any]])
        #expect(torrents.first?["hash_string"] != nil)
        #expect(torrents.first?["percent_done"] != nil)
        let unknown = await h.call(#"{"jsonrpc":"2.0","method":"no_such_method","id":"x"}"#)
        #expect((unknown.json?["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    @Test("Unknown methods and features the app doesn't offer fail politely")
    func unknown() async throws {
        let h = try await RPCHarness.make()
        let r = await h.call(#"{"method":"frobnicate"}"#)
        #expect((r.json?["result"] as? String)?.contains("not recognized") == true)
        let close = await h.call(#"{"method":"session-close"}"#)
        #expect(close.json?["result"] as? String != "success")
    }

    @Test("Turned off, the endpoint doesn't exist")
    func disabled() async throws {
        let h = try await RPCHarness.make(enabled: false)
        #expect(await h.send(body: "{}", headers: ["Authorization": RPCHarness.basic()]).status == 404)
    }

    @Test("A foreign Origin is refused before sign-in, like the browser remote")
    func foreignOrigin() async throws {
        let h = try await RPCHarness.make()
        let r = await h.send(body: "{}", headers: ["Authorization": RPCHarness.basic(), "Origin": "https://evil.example"])
        #expect(r.status == 403)
    }

    @Test("The plain-HTTP listener serves only the Transmission protocol")
    func transmissionOnly() async throws {
        let h = try await RPCHarness.make(transmissionOnly: true)
        #expect(await h.send("GET", "/").status == 404)
        #expect(await h.send("GET", "/api/session", headers: ["X-Torrentia-Request": "1"]).status == 404)
        #expect(await h.call(#"{"method":"session-get"}"#).status == 200)
    }

    @Test("A custom user name is required when set")
    func customUser() async throws {
        let h = try await RPCHarness.make(username: "remote-me")
        #expect(await h.call(#"{"method":"session-get"}"#).status == 401)
        #expect(await h.call(#"{"method":"session-get"}"#, auth: RPCHarness.basic("remote-me")).status == 200)
    }
}

@Suite("Browser remote controls")
struct BrowserControlsTests {
    @Test("/api/rpc needs a signed-in session and the CSRF token")
    func needsSession() async throws {
        let h = try await PipelineHarness.make()
        let body = #"{"method":"torrent-get","arguments":{"fields":["id","name"]}}"#
        #expect(await h.send("POST", "/api/rpc", body: body).status == 401)
        let session = try await h.login()
        let noCSRF = await h.send("POST", "/api/rpc", body: body, headers: ["Cookie": session.cookie])
        #expect(noCSRF.status == 403)
        let ok = await h.authed("POST", "/api/rpc", body: body, session: session)
        #expect(ok.status == 200)
        #expect(ok.json?["result"] as? String == "success")
    }

    @Test("Works even when Transmission apps are turned off")
    func independentOfTransmissionSetting() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let r = await h.authed("POST", "/api/rpc", body: #"{"method":"torrent-start","arguments":{"ids":["\#(RemoteFixtures.idA.rawValue)"]}}"#,
                               session: session)
        #expect(r.json?["result"] as? String == "success")
        #expect(await h.dataSource.performed.contains(.start([RemoteFixtures.idA])))
    }
}

@Suite("Transmission protocol helpers")
struct TransmissionHelperTests {
    @Test("Basic credentials parse, including colons in the password")
    func basic() {
        let header = "Basic " + Data("user:pa:ss".utf8).base64EncodedString()
        let parsed = TransmissionRPC.basicCredentials(header)
        #expect(parsed?.0 == "user")
        #expect(parsed?.1 == "pa:ss")
        #expect(TransmissionRPC.basicCredentials("Bearer abc") == nil)
        #expect(TransmissionRPC.basicCredentials("Basic !!!") == nil)
    }

    @Test("snake_case conversion matches Transmission 4.1's names")
    func snake() {
        #expect(TransmissionKeys.snake("downloadDir") == "download_dir")
        #expect(TransmissionKeys.snake("peer-limit") == "peer_limit")
        #expect(TransmissionKeys.snake("isUTP") == "is_utp")
        #expect(TransmissionKeys.snake("hashString") == "hash_string")
        #expect(TransmissionKeys.snake("speed-limit-down-enabled") == "speed_limit_down_enabled")
        #expect(TransmissionKeys.legacy("percent_done") == "percentDone")
        #expect(TransmissionKeys.legacy("files_wanted") == "files-wanted")
    }

    @Test("Tracker lists split into tiers on blank lines")
    func trackerList() {
        let entries = TransmissionFields.parseTrackerList("https://a/ann\nhttps://b/ann\n\n\nudp://c:80\nhttps://a/ann")
        #expect(entries.map(\.url) == ["https://a/ann", "https://b/ann", "udp://c:80"])
        #expect(entries.map(\.tier) == [0, 0, 1])
    }

    @Test("Peer endpoints split for IPv4 and IPv6")
    func endpoints() {
        #expect(TransmissionFields.splitEndpoint("1.2.3.4:6881") == ("1.2.3.4", 6881))
        #expect(TransmissionFields.splitEndpoint("[2001:db8::1]:51413") == ("2001:db8::1", 51413))
    }

    @Test("Older remote settings decode with the new options off")
    func legacyRemoteConfiguration() throws {
        let json = #"{"isEnabled":true,"port":47821,"allowLAN":false}"#
        let c = try JSONDecoder().decode(RemoteAccessConfiguration.self, from: Data(json.utf8))
        #expect(!c.transmissionRPCEnabled && !c.plainHTTPForTransmission)
        #expect(c.transmissionUsername == "torrentia" && c.plainHTTPPort == 9091 && c.advertiseOnNetwork)
        var bad = c
        bad.transmissionRPCEnabled = true; bad.plainHTTPForTransmission = true; bad.plainHTTPPort = 47821
        #expect(!bad.validationProblems().isEmpty)
    }
}
