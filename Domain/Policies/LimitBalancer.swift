import Foundation

/// Works out each torrent's engine speed limits from the user's own limits, bandwidth
/// groups, transfer priorities and the "ignore global limits" option.
///
/// libtorrent applies one global limit to every peer and has no torrent priority. When any
/// torrent has a non-normal priority or ignores the global limit, Torrentia lifts the
/// engine's global limit in that direction and shares it out itself through per-torrent
/// limits, by priority weight, every few seconds. Otherwise the engine enforces the global
/// limit natively and this only combines per-torrent and group limits.
public enum LimitBalancer {
    public struct Member: Sendable, Equatable {
        public var id: TorrentID
        public var groupID: UUID?
        public var priority: BandwidthPriority
        public var ignoresGlobal: Bool
        /// The user's own limits for this torrent (0 = none).
        public var userDown: Int
        public var userUp: Int
        /// Whether it's transferring (or wants to) right now.
        public var isActive: Bool
        /// Current rates, used to hand unused share to torrents that can use it.
        public var downRate: Int
        public var upRate: Int

        public init(id: TorrentID, groupID: UUID? = nil, priority: BandwidthPriority = .normal, ignoresGlobal: Bool = false,
                    userDown: Int = 0, userUp: Int = 0, isActive: Bool = true, downRate: Int = 0, upRate: Int = 0) {
            self.id = id; self.groupID = groupID; self.priority = priority; self.ignoresGlobal = ignoresGlobal
            self.userDown = userDown; self.userUp = userUp; self.isActive = isActive
            self.downRate = downRate; self.upRate = upRate
        }
    }

    public struct Result: Sendable, Equatable {
        /// Engine limits per torrent (0 = none).
        public var limits: [TorrentID: (down: Int, up: Int)]
        /// Whether Torrentia, not the engine, enforces the global limit in each direction.
        public var managesGlobalDown: Bool
        public var managesGlobalUp: Bool

        public static func == (a: Result, b: Result) -> Bool {
            a.managesGlobalDown == b.managesGlobalDown && a.managesGlobalUp == b.managesGlobalUp
                && a.limits.count == b.limits.count
                && a.limits.allSatisfy { k, v in b.limits[k].map { $0.down == v.down && $0.up == v.up } ?? false }
        }
    }

    /// Whether the balancer must take over a global limit: one is set, and some torrent
    /// would be treated differently from the rest.
    public static func managesGlobal(limit: Int, members: [Member]) -> Bool {
        limit > 0 && members.contains { $0.ignoresGlobal || $0.priority != .normal }
    }

    public static func compute(members: [Member], groups: [BandwidthGroup], globalDown: Int, globalUp: Int) -> Result {
        let manageDown = managesGlobal(limit: globalDown, members: members)
        let manageUp = managesGlobal(limit: globalUp, members: members)
        let downShares = manageDown ? shares(of: globalDown, members: members, rate: \.downRate) : [:]
        let upShares = manageUp ? shares(of: globalUp, members: members, rate: \.upRate) : [:]

        // Group shares, as before: each limited group splits its limit between its members.
        var groupDown: [TorrentID: Int] = [:], groupUp: [TorrentID: Int] = [:]
        for group in groups where group.downloadLimit > 0 || group.uploadLimit > 0 {
            let inGroup = members.filter { $0.groupID == group.id }
            guard !inGroup.isEmpty else { continue }
            let active = inGroup.filter(\.isActive).count
            let down = BandwidthGroup.distribute(limit: group.downloadLimit, activeMembers: active, idleMembers: inGroup.count - active)
            let up = BandwidthGroup.distribute(limit: group.uploadLimit, activeMembers: active, idleMembers: inGroup.count - active)
            for m in inGroup {
                groupDown[m.id] = m.isActive ? down.active : down.idle
                groupUp[m.id] = m.isActive ? up.active : up.idle
            }
        }

        var limits: [TorrentID: (down: Int, up: Int)] = [:]
        for m in members {
            let d = tightest([m.userDown, groupDown[m.id] ?? 0, downShares[m.id] ?? 0])
            let u = tightest([m.userUp, groupUp[m.id] ?? 0, upShares[m.id] ?? 0])
            limits[m.id] = (d, u)
        }
        return Result(limits: limits, managesGlobalDown: manageDown, managesGlobalUp: manageUp)
    }

    /// The smallest non-zero limit, or 0 when none applies.
    static func tightest(_ values: [Int]) -> Int { values.filter { $0 > 0 }.min() ?? 0 }

    /// Splits a global limit between the torrents that honour it, by priority weight. Active
    /// torrents that use much less than their share keep a margin above what they use, and
    /// the rest goes to the others. Idle ones keep a small floor so they can start again.
    static func shares(of limit: Int, members: [Member], rate: KeyPath<Member, Int>) -> [TorrentID: Int] {
        let honouring = members.filter { !$0.ignoresGlobal }
        guard !honouring.isEmpty else { return [:] }
        let active = honouring.filter(\.isActive)
        let idle = honouring.count - active.count
        let floor = max(1024, limit / 50)
        let reservedForIdle = active.isEmpty ? 0 : min(limit / 4, floor * idle)
        var result: [TorrentID: Int] = [:]
        for m in honouring where !m.isActive { result[m.id] = active.isEmpty ? limit : floor }
        guard !active.isEmpty else { return result }

        var pool = limit - reservedForIdle
        var open = active
        // Up to three passes: torrents that can't use their share are capped near their rate,
        // and what they leave is shared again between the rest.
        for _ in 0..<3 {
            let totalWeight = open.reduce(0) { $0 + $1.priority.weight }
            guard totalWeight > 0, !open.isEmpty else { break }
            var capped: [Member] = []
            for m in open {
                let share = pool * m.priority.weight / totalWeight
                let used = m[keyPath: rate]
                let margin = max(16 * 1024, used / 4)
                if used > 0, used + margin < share / 2 { capped.append(m) }
            }
            if capped.isEmpty { break }
            for m in capped {
                let cap = max(floor, m[keyPath: rate] + max(16 * 1024, m[keyPath: rate] / 4))
                result[m.id] = cap
                pool -= cap
            }
            let cappedIDs = Set(capped.map(\.id))
            open.removeAll { cappedIDs.contains($0.id) }
        }
        let totalWeight = open.reduce(0) { $0 + $1.priority.weight }
        for m in open { result[m.id] = max(floor, max(0, pool) * m.priority.weight / max(1, totalWeight)) }
        return result
    }
}
