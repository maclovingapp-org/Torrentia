import AppKit
import SwiftUI
import TorrentiaDomain
import TorrentiaEngine

/// Explains reachability, tests what can be tested locally, and gives exact firewall steps.
/// Never changes firewall or system settings itself.
struct NetworkHealthView: View {
    @Environment(AppModel.self) private var app
    @State private var result: NetworkDiagnostics.PortTestResult?
    @State private var testing = false
    @State private var outside: [OutsidePortCheck.Family: OutsidePortCheck.Outcome] = [:]
    @State private var checkingOutside = false
    @State private var swarm = SwarmPeers()

    var body: some View {
        let listen = app.listenStatus
        ScrollView {
            HStack(alignment: .top, spacing: 12) {
                diagnosisCard(listen)
                    .frame(maxWidth: .infinity)
                checksCard(listen)
                    .frame(maxWidth: .infinity)
            }
            .padding(12)
        }
        .scrollIndicators(.automatic)
        .frame(width: 900, height: 640)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("networkHealth")
    }

    // MARK: Left: diagram, diagnosis, fix

    private func diagnosisCard(_ listen: ListenStatus) -> some View {
        let nodes = nodeStates(listen)
        return VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "How peers reach you")).pulseLabelStyle().accessibilityAddTraits(.isHeader)
            ReachDiagram(nodes: nodes)
                .frame(height: 150)
                .padding(.top, 14)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(nodes.map { "\($0.title): \($0.word)" }.joined(separator: ", ")))

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: verdictSymbol).font(.system(size: 14, weight: .medium)).foregroundStyle(verdictTint)
                    .accessibilityHidden(true)
                Text(verdictTitle).font(Pulse.font(18, relativeTo: .title3)).foregroundStyle(Pulse.text)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.top, 16)
            Text(diagnosis(listen))
                .font(Pulse.font(12.5))
                .foregroundStyle(Pulse.text2)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            HStack(spacing: 8) {
                Button {
                    testing = true
                    Task {
                        result = await NetworkDiagnostics.testPort(app.listenStatus, incomingObserved: app.session.hasIncomingConnections)
                        testing = false
                    }
                } label: {
                    Label(testing ? String(localized: "Testing…") : String(localized: "Test Port"), systemImage: "stethoscope")
                }
                .buttonStyle(.pulsePrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(testing)
                .accessibilityIdentifier("networkHealth.test")
                Button(String(localized: "Open Network Settings")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.pulse)
                .accessibilityIdentifier("networkHealth.openSettings")
            }
            .padding(.top, 14)
            HStack(spacing: 8) {
                Button {
                    checkingOutside = true
                    outside = [:]
                    let port = app.listenStatus.listenPort
                    Task {
                        async let v4 = OutsidePortCheck.check(port: port, family: .ipv4)
                        async let v6 = OutsidePortCheck.check(port: port, family: .ipv6)
                        outside = [.ipv4: await v4, .ipv6: await v6]
                        checkingOutside = false
                    }
                } label: {
                    Label(checkingOutside ? String(localized: "Checking…") : String(localized: "Check from the Internet"), systemImage: "globe")
                }
                .buttonStyle(.pulse)
                .disabled(checkingOutside || app.listenStatus.listenPort <= 0)
                .accessibilityIdentifier("networkHealth.outsideCheck")
            }
            .padding(.top, 10)
            Text(String(localized: "Check from the Internet asks \(OutsidePortCheck.host), run by the Transmission project, to connect to your port. It sees your public address and port, and runs only when you press the button."))
                .font(Pulse.caption).foregroundStyle(Pulse.text3).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            if testing {
                PulseDotProgress(value: 0.5, tint: Pulse.amber, count: 24).frame(width: 140).padding(.top, 10)
                    .accessibilityLabel(Text("Testing the port"))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Fix it")).pulseLabelStyle()
                Text(String(localized: "If the macOS firewall is on, allow Torrentia to accept incoming connections:"))
                    .font(Pulse.small).foregroundStyle(Pulse.text2).fixedSize(horizontal: false, vertical: true)
                step(1, String(localized: "Open System Settings › Network › Firewall."))
                step(2, String(localized: "Click Options…"))
                step(3, String(localized: "Find Torrentia (or add it with +) and choose “Allow incoming connections”."))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous).strokeBorder(Pulse.fieldLine, lineWidth: 1))
            .padding(.top, 18)

            Text(String(localized: "Torrentia never turns the firewall off or changes it for you, and you don’t need to weaken any global security setting."))
                .font(Pulse.caption).foregroundStyle(Pulse.text3).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pulseCard()
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(Pulse.mono(10.5, .medium))
                .foregroundStyle(Pulse.text)
                .frame(width: 20, height: 20)
                .background(Pulse.card, in: Circle())
                .overlay(Circle().strokeBorder(Pulse.line2, lineWidth: 1))
            Text(text).font(Pulse.font(12.5)).foregroundStyle(Pulse.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Right: globe, raw checks, router

    private func checksCard(_ listen: ListenStatus) -> some View {
        @Bindable var app = app
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(localized: "Connections")).pulseLabelStyle().accessibilityAddTraits(.isHeader)
                Spacer()
                legend(Pulse.upload, String(localized: "you connected out · \(swarm.peers.filter { !$0.isIncoming }.count)"))
                legend(Pulse.green, String(localized: "came in · \(swarm.peers.filter(\.isIncoming).count)"))
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            DottedGlobe(peers: PeerLocator.shared.place(swarm.peers, byDirection: true))
                .frame(height: 196)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .task { swarm.start(app: app, torrents: 12) }
                .onDisappear { swarm.stop() }
            if !swarm.peers.isEmpty { PeerLocationCredit().frame(maxWidth: .infinity).padding(.bottom, 4) }

            VStack(spacing: 0) {
                check(String(localized: "Listening port"), listen.listenPort > 0 ? String(listen.listenPort) : String(localized: "Not listening"),
                      listen.listenPort > 0 ? .ok : .bad)
                check(String(localized: "Endpoints"), listen.listeningEndpoints.isEmpty ? "–" : listen.listeningEndpoints.joined(separator: "\n"),
                      listen.listeningEndpoints.isEmpty ? .neutral : .ok)
                check("UPnP", mappingText(listen.upnp), mappingLevel(listen.upnp))
                check("NAT-PMP", mappingText(listen.natpmp), mappingLevel(listen.natpmp))
                check(String(localized: "Public address"), listen.externalAddress.map { Redactor().redact($0) } ?? String(localized: "Unknown"),
                      listen.externalAddress == nil ? .neutral : .ok)
                check(String(localized: "Incoming peers"), app.session.hasIncomingConnections ? String(localized: "Seen since launch") : String(localized: "None seen yet"),
                      app.session.hasIncomingConnections ? .ok : .warn)
                check(String(localized: "DHT"), app.settings.engine.enableDHT ? String(localized: "\(app.session.dhtNodes) nodes") : String(localized: "Off"),
                      app.settings.engine.enableDHT ? .ok : .neutral)
                if let result {
                    check(String(localized: "Local listening test"), result.listeningLocally ? String(localized: "Accepting connections") : String(localized: "Failed"),
                          result.listeningLocally ? .ok : .bad)
                    check(String(localized: "Through your router"),
                          result.loopbackThroughRouter.map { $0 ? String(localized: "Reached Torrentia") : String(localized: "Didn’t connect (many routers don’t support this test)") }
                            ?? String(localized: "Not tested: public address unknown"),
                          result.loopbackThroughRouter.map { $0 ? CheckLevel.ok : .warn } ?? .neutral)
                }
                ForEach(OutsidePortCheck.Family.allCases, id: \.self) { family in
                    if let outcome = outside[family] {
                        switch outcome {
                        case .open: check(String(localized: "From the internet (\(family.rawValue))"), String(localized: "Port is open"), .ok)
                        case .closed: check(String(localized: "From the internet (\(family.rawValue))"), String(localized: "Port is closed"), .bad)
                        case .unavailable(let why): check(String(localized: "From the internet (\(family.rawValue))"), why, .neutral)
                        }
                    }
                }
                if !listen.listenErrors.isEmpty {
                    check(String(localized: "Errors"), listen.listenErrors.joined(separator: "\n"), .bad)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(get: { app.settings.engine.enableUPnP && app.settings.engine.enableNATPMP },
                                         set: { app.settings.engine.enableUPnP = $0; app.settings.engine.enableNATPMP = $0 })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Ask my router to forward the port")).font(Pulse.body).foregroundStyle(Pulse.text)
                            Text(String(localized: "UPnP and NAT-PMP. macOS may ask for Local Network access.")).font(Pulse.caption).foregroundStyle(Pulse.text3)
                        }
                    }
                    .accessibilityIdentifier("networkHealth.portMapping")
                    Text(String(localized: "If your provider uses carrier-grade NAT (common on mobile and some broadband), no setting on your Mac or router can open the port. Torrentia keeps working with outgoing connections."))
                        .font(Pulse.caption).foregroundStyle(Pulse.text3).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .overlay(alignment: .top) { Rectangle().fill(Pulse.line).frame(height: 1) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pulseCard()
    }

    private func legend(_ tint: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(text).font(Pulse.mono(10)).foregroundStyle(Pulse.text3)
        }
    }

    private enum CheckLevel { case ok, warn, bad, neutral }

    private func check(_ title: String, _ value: String, _ level: CheckLevel) -> some View {
        let tint: Color = switch level {
        case .ok: Pulse.green
        case .warn: Pulse.amber
        case .bad: Pulse.red
        case .neutral: Pulse.text3
        }
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(Pulse.small).foregroundStyle(Pulse.text)
            Spacer(minLength: 12)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(tint).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(value)
                    .font(Pulse.mono(11.5))
                    .foregroundStyle(level == .neutral ? Pulse.text2 : tint)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Pulse.line).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    // MARK: Diagram state

    private func nodeStates(_ listen: ListenStatus) -> [ReachDiagram.Node] {
        let mac: ReachDiagram.Node = listen.listenPort > 0 && listen.listenErrors.isEmpty
            ? .init(title: String(localized: "Mac"), word: String(localized: "listening"), tint: Pulse.green)
            : .init(title: String(localized: "Mac"), word: listen.listenPort > 0 ? String(localized: "errors") : String(localized: "not listening"), tint: Pulse.red)
        let states = [listen.upnp, listen.natpmp]
        let router: ReachDiagram.Node
        if states.contains(where: { if case .mapped = $0 { true } else { false } }) {
            router = .init(title: String(localized: "Router"), word: String(localized: "port mapped"), tint: Pulse.green)
        } else if states.contains(.pending) {
            router = .init(title: String(localized: "Router"), word: String(localized: "waiting"), tint: Pulse.amber)
        } else if states.contains(where: { if case .failed = $0 { true } else { false } }) {
            router = .init(title: String(localized: "Router"), word: String(localized: "mapping failed"), tint: Pulse.amber)
        } else {
            router = .init(title: String(localized: "Router"), word: String(localized: "not asked"), tint: Pulse.text3)
        }
        let peers: ReachDiagram.Node
        if app.session.hasIncomingConnections || verdict == .likelyReachable {
            peers = .init(title: String(localized: "Peers"), word: app.session.hasIncomingConnections ? String(localized: "connecting in") : String(localized: "can reach you"), tint: Pulse.green)
        } else if verdict == .likelyUnreachable {
            peers = .init(title: String(localized: "Peers"), word: String(localized: "can’t reach you"), tint: Pulse.red)
        } else {
            peers = .init(title: String(localized: "Peers"), word: String(localized: "none seen yet"), tint: Pulse.amber)
        }
        return [mac, router, peers]
    }

    private func diagnosis(_ listen: ListenStatus) -> String {
        if let explanation = result?.explanation { return explanation }
        if app.session.hasIncomingConnections {
            return String(localized: "Peers have connected in since launch, so incoming connections work.")
        }
        return String(localized: "Accepting incoming connections lets more peers reach you, which improves speeds and helps the swarm. Torrentia still works with outgoing connections only.")
    }

    private var verdict: NetworkDiagnostics.PortTestResult.Verdict? { result?.verdict }

    private var verdictTitle: String {
        switch verdict {
        case .likelyReachable?: String(localized: "Peers can likely reach you")
        case .likelyUnreachable?: String(localized: "Incoming connections aren’t working")
        case .unknown?: String(localized: "Reachability unconfirmed")
        case nil: app.session.hasIncomingConnections ? String(localized: "Peers are connecting in") : String(localized: "Not tested yet")
        }
    }

    private var verdictSymbol: String {
        switch verdict {
        case .likelyReachable?: "checkmark.circle.fill"
        case .likelyUnreachable?: "exclamationmark.triangle.fill"
        case .unknown?: "questionmark.circle.fill"
        case nil: app.session.hasIncomingConnections ? "checkmark.circle.fill" : "network"
        }
    }

    private var verdictTint: Color {
        switch verdict {
        case .likelyReachable?: Pulse.green
        case .likelyUnreachable?: Pulse.amber
        case .unknown?: Pulse.text3
        case nil: app.session.hasIncomingConnections ? Pulse.green : Pulse.text2
        }
    }

    private func mappingText(_ state: ListenStatus.MappingState) -> String {
        switch state {
        case .disabled: String(localized: "Off")
        case .pending: String(localized: "Waiting for the router…")
        case .mapped(let port, let transport): String(localized: "Mapped \(transport) port \(String(port))")
        case .failed(let message): String(localized: "Failed: \(message)")
        }
    }

    private func mappingLevel(_ state: ListenStatus.MappingState) -> CheckLevel {
        switch state {
        case .disabled: .neutral
        case .pending: .warn
        case .mapped: .ok
        case .failed: .warn
        }
    }
}

/// Mac → Router → Peers: three rings joined by dashed links, each with its state in words.
private struct ReachDiagram: View {
    struct Node {
        var title: String
        var word: String
        var tint: Color
    }
    let nodes: [Node]

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let radius: CGFloat = min(32, w / 12)
            let xs = (0..<nodes.count).map { i in w * (CGFloat(i) + 0.5) / CGFloat(nodes.count) }
            let cy = radius + 8
            ZStack(alignment: .topLeading) {
                ForEach(1..<nodes.count, id: \.self) { i in
                    Path { p in
                        p.move(to: CGPoint(x: xs[i - 1] + radius + 4, y: cy))
                        p.addLine(to: CGPoint(x: xs[i] - radius - 4, y: cy))
                    }
                    .stroke(nodes[i].tint, style: StrokeStyle(lineWidth: 1.2, dash: [3, 4]))
                }
                ForEach(Array(nodes.enumerated()), id: \.offset) { i, node in
                    ZStack {
                        Circle().fill(node.tint.opacity(0.14))
                        Circle().strokeBorder(node.tint, lineWidth: 1.2)
                        Image(systemName: symbol(i)).font(.system(size: radius * 0.5, weight: .regular)).foregroundStyle(Pulse.text)
                    }
                    .frame(width: radius * 2, height: radius * 2)
                    .position(x: xs[i], y: cy)
                    VStack(spacing: 3) {
                        Text(node.title).font(Pulse.font(12)).foregroundStyle(Pulse.text)
                        Text(node.word).font(Pulse.mono(10)).foregroundStyle(node.tint).lineLimit(1).fixedSize()
                    }
                    .position(x: xs[i], y: cy + radius + 26)
                }
            }
        }
    }

    private func symbol(_ index: Int) -> String {
        switch index {
        case 0: "laptopcomputer"
        case 1: "wifi.router"
        default: "person.3"
        }
    }
}
