import AppKit
import Foundation
import os
import Observation
import Security
import TorrentiaDomain
import TorrentiaEngine
import TorrentiaPersistence
import TorrentiaRemote

/// Bridges the optional Remote Access server to the app: Keychain-backed credentials,
/// a locally generated TLS certificate for LAN use, the engine as data source, and the
/// audit log. Disabled by default; loopback-only unless LAN is separately enabled.
@MainActor @Observable
final class RemoteAccessController {
    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored let credentials: RemoteCredentialManager
    @ObservationIgnored private var server: RemoteAccessServer?
    /// Plain-HTTP listener for Transmission apps, when that option is on.
    @ObservationIgnored private var plainServer: RemoteAccessServer?
    private(set) var status = RemoteServerStatus.stopped
    private(set) var plainStatus = RemoteServerStatus.stopped
    private(set) var lastError: String?
    private(set) var pairingCode: PairingCode?
    private(set) var sessions: [RemoteSession] = []
    /// Mirrors the persisted flag; the Keychain itself is only read when someone signs in.
    var hasPassword: Bool {
        get { app.settings.remotePasswordConfigured }
        set { if app.settings.remotePasswordConfigured != newValue { app.settings.remotePasswordConfigured = newValue } }
    }
    /// Shown once after generation; never persisted in plain text.
    var revealedPassword: String?

    init(app: AppModel) {
        self.app = app
        let storage: RemoteSecretStorage = app.environment.isUITesting ? InMemoryRemoteSecretStorage() : KeychainRemoteStorage(store: app.secrets)
        credentials = RemoteCredentialManager(storage: storage)
    }

    var isRunning: Bool { status.isRunning }
    private static let log = Logger(subsystem: "com.macloving.torrentia", category: "remote")

    /// Nothing here touches the Keychain unless Remote Access is on.
    func startIfEnabled() async {
        guard app.settings.remote.isEnabled else { return }
        await start()
    }

    /// Restarts the server for the current settings. Calls are serialised: overlapping
    /// changes would otherwise interleave stop/start and race for the listening port.
    func configurationChanged() async {
        let previous = reconfiguration
        let task = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await self.stop()
            if self.app.settings.remote.isEnabled { await self.start() }
        }
        reconfiguration = task
        await task.value
    }
    @ObservationIgnored private var reconfiguration: Task<Void, Never>?

    func start() async {
        let configuration = app.settings.remote
        lastError = nil
        await credentials.setSessionLifetime(minutes: configuration.sessionLifetimeMinutes)
        if !hasPassword {
            // A strong random password is created the first time; the user can view it once.
            if let generated = try? await credentials.generatePassword() {
                revealedPassword = generated
                hasPassword = true
            }
        }
        do {
            var identity: SecIdentity?
            if configuration.allowLAN {
                let made = try Self.makeIdentity(secrets: app.secrets, regenerate: false)
                if let fingerprint = made.fingerprint { app.settings.remoteCertificateFingerprint = fingerprint }
                identity = made.identity
            }
            let server = RemoteAccessServer(configuration: configuration, credentials: credentials,
                                            dataSource: RemoteDataSource(app: app), audit: RemoteAuditLog(library: app.library),
                                            tlsIdentity: identity)
            self.server = server
            status = try await server.start()
            Self.log.notice("Remote Access listening on port \(self.status.boundPort, privacy: .public)\(self.status.usesTLS ? " (TLS)" : "", privacy: .public)")
            if configuration.transmissionRPCEnabled && configuration.plainHTTPForTransmission {
                let plain = RemoteAccessServer(configuration: configuration, credentials: credentials,
                                               dataSource: RemoteDataSource(app: app), audit: RemoteAuditLog(library: app.library),
                                               tlsIdentity: nil, transmissionOnly: true, sharing: server)
                plainServer = plain
                do {
                    plainStatus = try await plain.start()
                } catch {
                    lastError = String(localized: "The plain HTTP port for Transmission apps couldn’t open: \(error.localizedDescription)")
                    plainServer = nil
                }
            }
        } catch {
            Self.log.error("Remote Access failed to start: \(String(describing: error), privacy: .public)")
            lastError = error.localizedDescription
            status = .stopped
            server = nil
        }
    }

    func stop() async {
        if let plainServer { await plainServer.stop() }
        plainServer = nil
        plainStatus = .stopped
        if let server { await server.stop() }
        server = nil
        status = .stopped
        pairingCode = nil
    }

    // MARK: Credentials

    func regeneratePassword() async {
        do {
            revealedPassword = try await credentials.generatePassword()
            hasPassword = true
            sessions = []
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setPassword(_ password: String) async throws {
        try await credentials.setPassword(password)
        hasPassword = true
        sessions = []
    }

    func createPairingCode() async {
        pairingCode = await credentials.createPairingCode()
    }

    func refreshSessions() async {
        sessions = await credentials.activeSessions()
        if let code = pairingCode, code.expires < Date() { pairingCode = nil }
    }

    func revoke(_ id: UUID) async {
        await credentials.revokeSession(id: id)
        await refreshSessions()
    }

    func revokeAll() async {
        await credentials.revokeAllSessions()
        await refreshSessions()
    }

    // MARK: TLS identity

    nonisolated private static let p12Account = "remote-access.tls-p12"
    nonisolated private static let p12PasswordAccount = "remote-access.tls-password"

    /// Loads the locally generated certificate, creating one on first use. The identity is
    /// imported into memory only; the PKCS#12 and its password live in the Keychain.
    /// Nonisolated and parameterised by Sendable inputs so the returned identity is a fresh,
    /// disconnected value that can be handed to the server actor.
    nonisolated static func makeIdentity(secrets: SecretStore, regenerate: Bool) throws -> (identity: SecIdentity, fingerprint: String?) {
        if !regenerate, let p12 = try? secrets.get(p12Account), let pw = try? secrets.get(p12PasswordAccount),
           let password = String(data: pw, encoding: .utf8), let identity = try? RemoteAccessCertificate.identity(pkcs12: p12, password: password) {
            return (identity, nil)
        }
        let host = ProcessInfo.processInfo.hostName
        let local = Host.current().localizedName.map { $0.replacingOccurrences(of: " ", with: "-") + ".local" }
        let names = Array(Set([host, local, "localhost"].compactMap { $0 }.filter { !$0.isEmpty })).sorted()
        let generated = try RemoteAccessCertificate.generate(hostNames: names, ipAddresses: NetworkDiagnostics.localAddresses() + ["127.0.0.1"])
        try secrets.set(generated.pkcs12, for: p12Account)
        try secrets.set(Data(generated.password.utf8), for: p12PasswordAccount)
        return (try RemoteAccessCertificate.identity(pkcs12: generated.pkcs12, password: generated.password), generated.fingerprint)
    }

    /// Replaces the certificate; takes effect when the server restarts.
    func regenerateCertificate() throws {
        let made = try Self.makeIdentity(secrets: app.secrets, regenerate: true)
        if let fingerprint = made.fingerprint { app.settings.remoteCertificateFingerprint = fingerprint }
    }

    // MARK: Audit

    func auditEntries() async -> [AuditEntry] {
        (try? await app.library.auditEntries(category: .remote, limit: 200)) ?? []
    }
}

/// Keychain storage for the password verifier (never the password itself).
struct KeychainRemoteStorage: RemoteSecretStorage {
    let store: SecretStore
    func set(_ data: Data, for account: String) throws { try store.set(data, for: account) }
    func get(_ account: String) throws -> Data? { try store.get(account) }
    func remove(_ account: String) throws { try store.remove(account) }
}

/// Sends remote-access events to the bounded audit log.
struct RemoteAuditLog: RemoteAuditSink {
    let library: LibraryDatabase
    func record(_ event: RemoteAuditEvent) async {
        await library.audit(AuditEntry(date: event.date, category: .remote, event: event.event,
                                       detail: "\(event.remoteAddress) \(event.detail)", succeeded: event.succeeded))
    }
}

/// Exposes the library to the remote interface. Reads hop to the main actor briefly to copy
/// immutable snapshots; commands go through the same paths as the Mac UI.
struct RemoteDataSource: RemoteControlDataSource {
    let app: AppModel

    func remoteTorrents() async -> [TorrentSnapshot] {
        await MainActor.run { app.store.rows.values.map(\.snapshot) }
    }

    func remoteSession() async -> SessionSnapshot {
        await MainActor.run { app.session }
    }

    func remoteDetail(_ id: TorrentID) async -> RemoteTorrentDetail? {
        guard let snapshot = await MainActor.run(body: { app.store.rows[id]?.snapshot }) else { return nil }
        let engine = await MainActor.run { app.engine }
        let files = await engine.files(id) ?? []
        let trackers = await engine.trackers(id) ?? []
        return RemoteTorrentDetail(snapshot: snapshot, fileStatuses: files, trackerStatuses: trackers)
    }

    func remotePerform(_ command: RemoteCommand) async throws {
        try await MainActor.run {
            switch command {
            case .start(let ids): app.start(ids)
            case .pause(let ids): app.pause(ids)
            case .remove(let ids, let deleteData):
                let rows = ids.compactMap { app.store.rows[$0] }
                app.performRemoval(RemovalRequest(torrentIDs: ids, deleteData: deleteData, names: rows.map(\.name),
                                                  destinations: rows.map(\.snapshot.savePath), totalBytes: 0))
            case .addMagnet(let text):
                guard let magnet = try? MagnetLink(parsing: text) else { throw EngineError.invalidMagnet(text) }
                app.add.addMagnet(magnet, origin: .remote)
            case .addTorrentURL(let url): app.add.fetch(url, origin: .remote)
            case .addTorrentFile(let data): app.add.addTorrentData(data, displayName: "Remote upload", origin: .remote)
            }
        }
    }
}
