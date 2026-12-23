import Foundation

/// Brute-force protection for `/api/login` and `/api/pair`.
///
/// * Per address: once `perAddressLimit` failures accumulate (with no quiet gap longer than
///   `window` between them), further attempts are refused for an exponentially growing
///   delay: 1 min, 2 min, 4 min … capped at 1 hour. Success clears the address.
/// * Globally: `globalLimit` failures per minute from all addresses together pauses every
///   login briefly, which blunts guessing spread over many source addresses.
///
/// A value type so the request pipeline can own it inside its actor and tests can drive it
/// with an explicit clock.
struct LoginThrottle: Sendable {
    enum Decision: Equatable {
        case allowed
        case throttled(retryAfter: Int)
    }

    private struct Record: Sendable {
        var count: Int
        var last: Date
    }

    var perAddressLimit = 5
    var window: TimeInterval = 15 * 60
    var baseDelay: TimeInterval = 60
    var maximumDelay: TimeInterval = 3600
    var globalLimit = 20
    var globalWindow: TimeInterval = 60
    /// Bounds memory if an attacker rotates through many addresses.
    var maximumTrackedAddresses = 4096

    private var records: [String: Record] = [:]
    private var globalFailures: [Date] = []

    func check(address: String, now: Date) -> Decision {
        let recentGlobal = globalFailures.filter { now.timeIntervalSince($0) < globalWindow }
        if recentGlobal.count >= globalLimit, let oldest = recentGlobal.min() {
            return .throttled(retryAfter: Self.seconds(globalWindow - now.timeIntervalSince(oldest)))
        }
        guard let record = liveRecord(address, now: now), record.count >= perAddressLimit else { return .allowed }
        let remaining = delay(for: record.count) - now.timeIntervalSince(record.last)
        return remaining > 0 ? .throttled(retryAfter: Self.seconds(remaining)) : .allowed
    }

    mutating func recordFailure(address: String, now: Date) {
        globalFailures = globalFailures.filter { now.timeIntervalSince($0) < globalWindow } + [now]
        let previous = liveRecord(address, now: now)?.count ?? 0
        records[address] = Record(count: previous + 1, last: now)
        if records.count > maximumTrackedAddresses {
            records = records.filter { liveRecord($0.key, now: now) != nil }
        }
    }

    mutating func recordSuccess(address: String) {
        records.removeValue(forKey: address)
    }

    /// The record, unless it has gone quiet for longer than the window plus any lockout.
    private func liveRecord(_ address: String, now: Date) -> Record? {
        guard let record = records[address] else { return nil }
        let lockout = record.count >= perAddressLimit ? delay(for: record.count) : 0
        return now.timeIntervalSince(record.last) < window + lockout ? record : nil
    }

    private func delay(for count: Int) -> TimeInterval {
        let exponent = Double(min(32, max(0, count - perAddressLimit)))
        return min(maximumDelay, baseDelay * pow(2, exponent))
    }

    private static func seconds(_ interval: TimeInterval) -> Int {
        max(1, Int(interval.rounded(.up)))
    }
}
