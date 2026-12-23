import SwiftUI
import TorrentiaDomain

// MARK: - LCD digits

/// Seven-segment digits for large numbers. Draws 0–9, ".", ",", ":", "-", "%", "h", "d" as
/// segments; anything else (units, letters) falls back to Sora beside the digits. Unlit segments
/// show very faintly, like a real display.
struct LCDText: View {
    let text: String
    var size: CGFloat
    var color: Color = Pulse.text
    @ScaledMetric private var scale: CGFloat = 1

    var body: some View {
        let height = size * 0.74 * scale
        HStack(alignment: .lastTextBaseline, spacing: height * 0.12) {
            ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
                if run.isDigits {
                    LCDRun(text: run.text, height: height)
                        .fill(color)
                        .frame(width: LCDRun.width(of: run.text, height: height), height: height)
                        .background(LCDRun(text: run.text, height: height, ghost: true).fill(color.opacity(0.045)))
                        // A soft glow reads as a lit display on dark; on light it only smears the digits.
                        .shadow(color: color.opacity(0.18), radius: 6)
                } else {
                    Text(run.text).font(Pulse.font(size * 0.42 * scale, .light)).foregroundStyle(color.opacity(0.85))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(text))
    }

    private struct Run { var text: String; var isDigits: Bool }

    private var runs: [Run] {
        var result: [Run] = []
        for character in text {
            let digit = LCDRun.supported.contains(character)
            if let last = result.last, last.isDigits == digit {
                result[result.count - 1].text.append(character)
            } else {
                result.append(Run(text: String(character), isDigits: digit))
            }
        }
        return result.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty || $0.isDigits }
    }
}

/// The segment geometry for a run of LCD characters.
struct LCDRun: Shape {
    let text: String
    let height: CGFloat
    var ghost = false

    static let supported = Set("0123456789.,:-%hd ")
    private static let map: [Character: String] = [
        "0": "abcdef", "1": "bc", "2": "abged", "3": "abgcd", "4": "fgbc", "5": "afgcd", "6": "afgedc",
        "7": "abc", "8": "abcdefg", "9": "abcdfg", "-": "g", "h": "fegc", "d": "bcdeg",
    ]

    static func width(of text: String, height h: CGFloat) -> CGFloat {
        let t = h * 0.13, w = h * 0.54, sp = h * 0.14
        var x: CGFloat = 0
        for c in text {
            switch c {
            case ".", ",": x += t * 0.4
            case ":": x += t + sp
            case " ": x += w * 0.5
            default: x += w + sp
            }
        }
        return max(1, x - sp)
    }

    func path(in rect: CGRect) -> Path {
        let h = height, t = h * 0.13, w = h * 0.54, g = t * 0.2, sp = h * 0.14
        var path = Path()
        var x: CGFloat = 0
        func hs(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat) {
            path.addLines([CGPoint(x: x0, y: y), CGPoint(x: x0 + t / 2, y: y - t / 2), CGPoint(x: x1 - t / 2, y: y - t / 2),
                           CGPoint(x: x1, y: y), CGPoint(x: x1 - t / 2, y: y + t / 2), CGPoint(x: x0 + t / 2, y: y + t / 2)])
            path.closeSubpath()
        }
        func vs(_ xm: CGFloat, _ y0: CGFloat, _ y1: CGFloat) {
            path.addLines([CGPoint(x: xm, y: y0), CGPoint(x: xm + t / 2, y: y0 + t / 2), CGPoint(x: xm + t / 2, y: y1 - t / 2),
                           CGPoint(x: xm, y: y1), CGPoint(x: xm - t / 2, y: y1 - t / 2), CGPoint(x: xm - t / 2, y: y0 + t / 2)])
            path.closeSubpath()
        }
        for c in text {
            switch c {
            case ".", ",":
                if !ghost { path.addRoundedRect(in: CGRect(x: x - sp * 0.62, y: h - t, width: t, height: t), cornerSize: CGSize(width: t * 0.2, height: t * 0.2)) }
                x += t * 0.4
                continue
            case ":":
                if !ghost {
                    path.addRect(CGRect(x: x, y: h * 0.26, width: t, height: t))
                    path.addRect(CGRect(x: x, y: h * 0.62, width: t, height: t))
                }
                x += t + sp
                continue
            case " ":
                x += w * 0.5
                continue
            case "%":
                if !ghost {
                    let q = w * 0.34, x0 = x + w * 0.88, y0 = t * 0.4, x1 = x + w * 0.12, y1 = h - t * 0.4
                    let dx = x0 - x1, dy = y1 - y0, l = hypot(dx, dy), nx = dy / l * t / 2, ny = dx / l * t / 2
                    path.addLines([CGPoint(x: x0 + nx, y: y0 + ny), CGPoint(x: x0 - nx, y: y0 - ny),
                                   CGPoint(x: x1 - nx, y: y1 - ny), CGPoint(x: x1 + nx, y: y1 + ny)])
                    path.closeSubpath()
                    let ring = t * 0.62
                    for origin in [CGPoint(x: x, y: 0), CGPoint(x: x + w - q - ring, y: h - q * 1.25 - ring)] {
                        let outer = CGRect(x: origin.x, y: origin.y, width: q + ring, height: q * 1.25 + ring)
                        path.addRoundedRect(in: outer, cornerSize: CGSize(width: ring, height: ring))
                        path.addRoundedRect(in: outer.insetBy(dx: ring, dy: ring), cornerSize: CGSize(width: ring * 0.3, height: ring * 0.3))
                    }
                }
                x += w + sp
                continue
            default:
                let lit = ghost ? "abcdefg" : (Self.map[c] ?? "")
                if lit.contains("a") { hs(x + t / 2 + g, x + w - t / 2 - g, t / 2) }
                if lit.contains("g") { hs(x + t / 2 + g, x + w - t / 2 - g, h / 2) }
                if lit.contains("d") { hs(x + t / 2 + g, x + w - t / 2 - g, h - t / 2) }
                if lit.contains("f") { vs(x + t / 2, t / 2 + g, h / 2 - g) }
                if lit.contains("b") { vs(x + w - t / 2, t / 2 + g, h / 2 - g) }
                if lit.contains("e") { vs(x + t / 2, h / 2 + g, h - t / 2 - g) }
                if lit.contains("c") { vs(x + w - t / 2, h / 2 + g, h - t / 2 - g) }
                x += w + sp
            }
        }
        // A slight forward slant, like a real display.
        return path.applying(CGAffineTransform(a: 1, b: 0, c: -0.1, d: 1, tx: h * 0.1, ty: 0))
            .applying(CGAffineTransform(translationX: rect.minX, y: rect.minY))
    }
}

// MARK: - Speed dome

/// Rings of dots across a half circle; the lit share is speed against the active limit.
struct SpeedDome: View {
    var fraction: Double
    var idle = false

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height, cx = w / 2, cy = h - 6
            for k in 0..<6 {
                let radius = h * 0.5 + CGFloat(k) * h * 0.075
                let count = 13 + k * 3
                let dot = (4.6 - CGFloat(k) * 0.32) * h / 168
                for j in 0..<count {
                    let t = Double(j) / Double(count - 1)
                    let angle = Double.pi - t * Double.pi
                    let x = cx + CGFloat(cos(angle)) * radius, y = cy - CGFloat(sin(angle)) * radius
                    let lit = !idle && t <= fraction
                    let rect = CGRect(x: x - dot, y: y - dot, width: dot * 2, height: dot * 2)
                    var layer = context
                    if lit && k < 3 { layer.addFilter(.shadow(color: Pulse.green.opacity(0.7), radius: 3)) }
                    layer.fill(Path(ellipseIn: rect), with: .color(lit ? Pulse.green.opacity(1 - Double(k) * 0.1) : Pulse.green.opacity(0.13)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - State card

/// The glowing card that carries a torrent's state in the focus view.
struct StateCardBackground: View {
    var tint: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Pulse.Radius.stateCard, style: .continuous)
        ZStack {
            LinearGradient(colors: [tint.mix(with: .black, by: 0.72), tint.mix(with: .black, by: 0.88), tint.mix(with: .black, by: 0.94)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [tint.mix(with: .white, by: 0.25).opacity(0.62), .clear],
                           center: UnitPoint(x: 0.5, y: -0.18), startRadius: 0, endRadius: 230)
            RadialGradient(colors: [tint.mix(with: .black, by: 0.3).opacity(0.45), .clear],
                           center: UnitPoint(x: 1, y: 1.05), startRadius: 0, endRadius: 200)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        .overlay(alignment: .top) {
            shape.stroke(LinearGradient(colors: [Color.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
        }
        .shadow(color: tint.opacity(0.35), radius: 26, y: 18)
    }
}

// MARK: - Sparkline

/// Recent samples of a rate as an area chart. `ceiling` puts two charts on one scale; without
/// it the chart scales to its own highest sample.
struct RateSparkline: View {
    var samples: [Double]
    var tint: Color = Pulse.green
    var ceiling: Double? = nil
    var showsGrid = true

    var body: some View {
        Canvas { context, size in
            if showsGrid {
                for f in [0.25, 0.5, 0.75] {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: size.height * f)); line.addLine(to: CGPoint(x: size.width, y: size.height * f))
                    context.stroke(line, with: .color(Pulse.line), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                }
            }
            guard samples.count > 1, let top = ceiling ?? samples.max(), top > 0 else { return }
            let step = size.width / CGFloat(samples.count - 1)
            let points = samples.enumerated().map { CGPoint(x: CGFloat($0.offset) * step, y: size.height - CGFloat($0.element / top) * size.height * 0.9) }
            var stroke = Path(); stroke.addLines(points)
            var area = stroke; area.addLine(to: CGPoint(x: size.width, y: size.height)); area.addLine(to: CGPoint(x: 0, y: size.height)); area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.35), tint.opacity(0)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(stroke, with: .color(tint), lineWidth: 1.6)
            if let last = points.last { context.fill(Path(ellipseIn: CGRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7)), with: .color(tint)) }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Dotted globe

/// A point on the globe: a peer, with its traffic.
struct GlobePeer: Identifiable, Hashable {
    let id: String
    var latitude: Double
    var longitude: Double
    var title: String
    var detail: String
    var receiving: Bool
    var sending: Bool
}

/// A dotted world you can spin with the pointer. Land comes from a 1° Natural Earth mask bundled
/// with the app. Turns slowly on its own unless Reduce Motion is on.
struct DottedGlobe: View {
    var peers: [GlobePeer] = []
    /// Where "you" sit, from the Mac's time zone.
    var home: (latitude: Double, longitude: Double)? = TimeZoneLocation.current
    var onHover: (GlobePeer?) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var yaw: Double = -(TimeZoneLocation.current?.longitude ?? 12) * .pi / 180
    @State private var pitch: Double = 28 * .pi / 180
    @State private var dragStart: (Double, Double)?
    /// When the globe last stood still. It starts with home facing you and turns after a pause.
    @State private var lastInteraction = Date.now
    @State private var hoveredID: String?
    @State private var isOccluded = false
    @State private var hoverPoint: CGPoint = .zero

    /// The sphere's radius as a share of the frame's shorter side. Arcs rise up to 15% above the
    /// surface, so this leaves them (and their glow) inside the frame instead of being clipped.
    static let radiusFactor: CGFloat = 0.425
    private static let arcHeight = (toward: 0.15, away: 0.075)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || isOccluded)) { timeline in
            let now = timeline.date
            Canvas { context, size in
                draw(in: &context, size: size, yaw: yaw + spin(at: now), time: now.timeIntervalSinceReferenceDate)
            }
            .overlay(alignment: .topLeading) {
                if dragStart == nil, let hovered = peers.first(where: { $0.id == hoveredID }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hovered.title).font(Pulse.font(11, .medium))
                        Text(hovered.detail).font(Pulse.mono(10)).foregroundStyle(Pulse.text2)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(Pulse.menu, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Pulse.fieldLine, lineWidth: 1))
                    .fixedSize()
                    .offset(x: hoverPoint.x - 40, y: hoverPoint.y - 52)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { g in
                    if dragStart == nil { settle(); dragStart = (yaw, pitch) }
                    guard let start = dragStart else { return }
                    yaw = start.0 + g.translation.width * 0.006
                    pitch = min(1.2, max(-1.2, start.1 + g.translation.height * 0.006))
                }
                .onEnded { _ in dragStart = nil; lastInteraction = .now })
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hoverPoint = point
                    let found = peerNear(point, yaw: yaw + spin(at: .now))
                    if found?.id != hoveredID { settle(); hoveredID = found?.id; onHover(found) }
                case .ended:
                    if hoveredID != nil { settle(); hoveredID = nil; onHover(nil) }
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { lastSize = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)) { _ in
            isOccluded = !NSApp.occlusionState.contains(.visible)
        }
        .pointerStyle(dragStart == nil ? .grabIdle : .grabActive)
        .accessibilityElement()
        .accessibilityLabel(Text("Globe of peers"))
        .accessibilityValue(Text("\(peers.count) peers"))
    }

    // Size of the last drawn globe, for hover hit-testing.
    @State private var lastSize: CGSize = .zero

    /// How far the globe has turned on its own since it last stood still. It holds still while
    /// it's dragged or a peer is under the pointer.
    private func spin(at date: Date) -> Double {
        guard !reduceMotion, dragStart == nil, hoveredID == nil else { return 0 }
        return max(0, date.timeIntervalSince(lastInteraction) - 1.6) * 0.042
    }

    /// Keeps the turn so far and restarts the pause, so the globe never jumps back.
    private func settle() {
        yaw += spin(at: .now)
        lastInteraction = .now
    }

    private func peerNear(_ point: CGPoint, yaw: Double) -> GlobePeer? {
        guard lastSize != .zero else { return nil }
        let r = min(lastSize.width, lastSize.height) * Self.radiusFactor, cx = lastSize.width / 2, cy = lastSize.height / 2
        let view = GlobeRotation(yaw: yaw, pitch: pitch)
        var best: (GlobePeer, CGFloat)?
        for peer in peers {
            let p = view.project(GlobeMath.vector(peer.latitude, peer.longitude))
            guard p.z > 0 else { continue }
            let d = hypot(cx + p.x * r - point.x, cy - p.y * r - point.y)
            if d < 11, d < (best?.1 ?? .infinity) { best = (peer, d) }
        }
        return best?.0
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, yaw: Double, time: Double) {
        let view = GlobeRotation(yaw: yaw, pitch: pitch)
        let r = min(size.width, size.height) * Self.radiusFactor, cx = size.width / 2, cy = size.height / 2
        let disc = Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        context.fill(disc, with: .radialGradient(Gradient(colors: [Pulse.seeding.opacity(0.16), Pulse.seeding.opacity(0.04), .clear]),
                                                 center: CGPoint(x: cx - r * 0.3, y: cy - r * 0.4), startRadius: r * 0.1, endRadius: r * 1.05))
        context.stroke(disc, with: .color(Pulse.text.opacity(0.07)), lineWidth: 1)
        let dot = max(0.9, r / 88)
        var near = Path(), far = Path()
        for v in GlobeMath.land {
            guard view.depth(v) > 0 else { continue }
            let p = view.project(v)
            let s = dot * (0.75 + 0.25 * p.z)
            let rect = CGRect(x: cx + p.x * r - s, y: cy - p.y * r - s, width: s * 2, height: s * 2)
            if p.z > 0.45 { near.addEllipse(in: rect) } else { far.addEllipse(in: rect) }
        }
        context.fill(far, with: .color(Pulse.text.opacity(0.3)))
        context.fill(near, with: .color(Pulse.text.opacity(0.72)))

        let homeVector = home.map { GlobeMath.vector($0.latitude, $0.longitude) }
        if let homeVector {
            // One arc per direction: data coming to you rides the higher green arc, data you send
            // rides the lower purple one, so a peer doing both shows both.
            for peer in peers {
                let from = GlobeMath.vector(peer.latitude, peer.longitude)
                if peer.receiving {
                    drawArc(from: from, to: homeVector, toward: true, seed: peer.id.hashValue,
                            context: &context, r: r, cx: cx, cy: cy, view: view, time: time)
                }
                if peer.sending {
                    drawArc(from: from, to: homeVector, toward: false, seed: peer.id.hashValue,
                            context: &context, r: r, cx: cx, cy: cy, view: view, time: time)
                }
            }
        }
        for peer in peers {
            let p = view.project(GlobeMath.vector(peer.latitude, peer.longitude))
            guard p.z > 0 else { continue }
            let color = peer.receiving ? Pulse.green : (peer.sending ? Pulse.upload : Pulse.text.opacity(0.6))
            let big = peer.id == hoveredID
            let s: CGFloat = big ? 4 : (peer.receiving || peer.sending ? 2.6 : 1.9)
            var layer = context
            if peer.receiving || peer.sending { layer.addFilter(.shadow(color: color, radius: 4)) }
            layer.fill(Path(ellipseIn: CGRect(x: cx + p.x * r - s, y: cy - p.y * r - s, width: s * 2, height: s * 2)), with: .color(color))
            if peer.receiving && peer.sending {   // both ways: a purple ring round the green dot
                context.stroke(Path(ellipseIn: CGRect(x: cx + p.x * r - s - 2, y: cy - p.y * r - s - 2, width: s * 2 + 4, height: s * 2 + 4)),
                               with: .color(Pulse.upload), lineWidth: 1)
            }
            if big { context.stroke(Path(ellipseIn: CGRect(x: cx + p.x * r - 7, y: cy - p.y * r - 7, width: 14, height: 14)), with: .color(.white), lineWidth: 1.2) }
        }
        if let homeVector {
            let p = view.project(homeVector)
            if p.z > 0 {
                let pulse = reduceMotion ? 0 : (time / 1.4).truncatingRemainder(dividingBy: 1)
                let x = cx + p.x * r, y = cy - p.y * r
                context.stroke(Path(ellipseIn: CGRect(x: x - 4 - 8 * pulse, y: y - 4 - 8 * pulse, width: 8 + 16 * pulse, height: 8 + 16 * pulse)),
                               with: .color(Pulse.text.opacity(0.7 - 0.6 * pulse)), lineWidth: 1.2)
                context.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(Pulse.text))
            }
        }
    }

    /// A great-circle arc between a peer and you, with packets travelling toward whoever receives.
    private func drawArc(from a: SIMD3<Double>, to b: SIMD3<Double>, toward: Bool, seed: Int, context: inout GraphicsContext,
                         r: CGFloat, cx: CGFloat, cy: CGFloat, view: GlobeRotation, time: Double) {
        let d = max(-1, min(1, (a * b).sum())), omega = acos(d)
        guard omega > 0.01 else { return }
        let so = sin(omega)
        let height = toward ? Self.arcHeight.toward : Self.arcHeight.away
        let steps = 48
        var points: [(CGPoint, Bool)] = []
        for i in 0...steps {
            let t = Double(i) / Double(steps), k1 = sin((1 - t) * omega) / so, k2 = sin(t * omega) / so
            let lift = 1 + height * sin(.pi * t) * min(1, omega + 0.3)
            let p = view.project((a * k1 + b * k2) * lift)
            points.append((CGPoint(x: cx + p.x * r, y: cy - p.y * r), p.z > -0.05 || hypot(p.x, p.y) > 1))
        }
        let color = toward ? Pulse.green : Pulse.upload
        var path = Path(); var pen = false
        for (point, visible) in points {
            if visible { pen ? path.addLine(to: point) : path.move(to: point); pen = true } else { pen = false }
        }
        context.stroke(path, with: .color(color.opacity(0.32)), lineWidth: 1)

        // Packets: three per arc, moving from the sender to the receiver (peer → you when you
        // download, you → peer when you upload). Static, evenly spaced, with Reduce Motion.
        let offset = Double(abs(seed % 997)) / 997
        var glow = context
        glow.addFilter(.shadow(color: color, radius: 3))
        for k in 0..<3 {
            var t = reduceMotion ? (Double(k) + 0.5) / 3 : ((time * 0.35 + offset + Double(k) / 3).truncatingRemainder(dividingBy: 1))
            if !toward { t = 1 - t }
            let index = min(steps, max(0, Int((t * Double(steps)).rounded())))
            guard points[index].1 else { continue }
            let point = points[index].0
            let fade = sin(.pi * t)   // fade in at the start, out at the end
            glow.fill(Path(ellipseIn: CGRect(x: point.x - 1.9, y: point.y - 1.9, width: 3.8, height: 3.8)),
                      with: .color(color.opacity(0.35 + 0.65 * fade)))
        }
    }
}

/// The globe's turn and tilt for one frame. The sines are worked out once here, not per dot.
struct GlobeRotation {
    private let ca: Double, sa: Double, cb: Double, sb: Double

    init(yaw: Double, pitch: Double) {
        ca = cos(yaw); sa = sin(yaw); cb = cos(pitch); sb = sin(pitch)
    }

    /// Toward the viewer when positive; dots behind the globe need nothing else.
    func depth(_ v: SIMD3<Double>) -> Double { v.y * sb + (v.z * ca - v.x * sa) * cb }

    func project(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let x1 = v.x * ca + v.z * sa, z1 = v.z * ca - v.x * sa
        return SIMD3(x1, v.y * cb - z1 * sb, v.y * sb + z1 * cb)
    }
}

enum GlobeMath {
    static func vector(_ latitude: Double, _ longitude: Double) -> SIMD3<Double> {
        let la = latitude * .pi / 180, lo = longitude * .pi / 180
        return SIMD3(cos(la) * sin(lo), sin(la), cos(la) * cos(lo))
    }

    /// Land dots on an even (Fibonacci) lattice, kept where the 1° mask says land.
    static let land: [SIMD3<Double>] = {
        guard let url = Bundle.main.url(forResource: "LandMask", withExtension: "bin"),
              let mask = try? Data(contentsOf: url), mask.count == 8100 else { return [] }
        let bytes = [UInt8](mask)
        func isLand(_ lat: Double, _ lon: Double) -> Bool {
            let row = min(179, max(0, Int(floor(90 - lat))))
            let col = ((Int(floor(lon + 180)) % 360) + 360) % 360
            let i = row * 360 + col
            return (bytes[i >> 3] >> (7 - UInt8(i & 7))) & 1 == 1
        }
        let n = 9000, golden = Double.pi * (3 - sqrt(5))
        var points: [SIMD3<Double>] = []
        for i in 0..<n {
            let y = 1 - 2 * (Double(i) + 0.5) / Double(n), radius = sqrt(1 - y * y), theta = golden * Double(i)
            let x = cos(theta) * radius, z = sin(theta) * radius
            if isLand(asin(y) * 180 / .pi, atan2(x, z) * 180 / .pi) { points.append(SIMD3(x, y, z)) }
        }
        return points
    }()
}

/// The Mac's rough position from its time zone (the zone's reference city), so "you" can be drawn
/// without any location lookup.
enum TimeZoneLocation {
    static var current: (latitude: Double, longitude: Double)? {
        let id = TimeZone.current.identifier
        if let known = cities[id] { return known }
        // Fall back to the zone's offset along the equator band most people live in.
        let hours = Double(TimeZone.current.secondsFromGMT()) / 3600
        return (30, hours * 15)
    }

    private static let cities: [String: (Double, Double)] = [
        "Europe/London": (51.5, -0.1), "Europe/Lisbon": (38.7, -9.1), "Europe/Paris": (48.9, 2.35), "Europe/Berlin": (52.5, 13.4),
        "Europe/Madrid": (40.4, -3.7), "Europe/Rome": (41.9, 12.5), "Europe/Amsterdam": (52.4, 4.9), "Europe/Stockholm": (59.3, 18.1),
        "Europe/Moscow": (55.8, 37.6), "Europe/Istanbul": (41, 29), "Asia/Dhaka": (23.8, 90.4), "Asia/Kolkata": (19.1, 72.9),
        "Asia/Tokyo": (35.7, 139.7), "Asia/Seoul": (37.6, 127), "Asia/Shanghai": (31.2, 121.5), "Asia/Singapore": (1.35, 103.8),
        "Asia/Dubai": (25.2, 55.3), "Asia/Bangkok": (13.8, 100.5), "Asia/Jakarta": (-6.2, 106.8), "Asia/Karachi": (24.9, 67),
        "Australia/Sydney": (-33.9, 151.2), "Pacific/Auckland": (-36.8, 174.8), "America/New_York": (40.7, -74),
        "America/Chicago": (41.9, -87.6), "America/Denver": (39.7, -105), "America/Los_Angeles": (34, -118.2),
        "America/Toronto": (43.7, -79.4), "America/Vancouver": (49.3, -123.1), "America/Mexico_City": (19.4, -99.1),
        "America/Sao_Paulo": (-23.5, -46.6), "America/Argentina/Buenos_Aires": (-34.6, -58.4), "Africa/Cairo": (30, 31.2),
        "Africa/Lagos": (6.5, 3.4), "Africa/Johannesburg": (-26.2, 28), "Africa/Nairobi": (-1.3, 36.8),
    ]
}
