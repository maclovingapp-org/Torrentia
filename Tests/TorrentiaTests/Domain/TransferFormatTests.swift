import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Transfer formatting")
struct TransferFormatTests {
    private let en = Locale(identifier: "en_US")
    private let de = Locale(identifier: "de_DE")

    // MARK: Speed

    @Test("Zero and negative speeds render as a dash by default")
    func speedZero() {
        #expect(TransferFormat.speed(0, locale: en) == "–")
        #expect(TransferFormat.speed(-100, locale: en) == "–")
    }

    @Test("Zero without the dash still renders a per-second amount")
    func speedZeroNoDash() {
        for value: Int64 in [0, -5] {
            let text = TransferFormat.speed(value, locale: en, zeroAsDash: false)
            #expect(text.hasSuffix("/s"))
            #expect(text.hasPrefix("0"))
            #expect(text != "–")
        }
    }

    @Test("Speeds use the locale's decimal separator")
    func speedLocales() {
        #expect(TransferFormat.speed(1_200_000, locale: en) == "1.2 MB/s")
        #expect(TransferFormat.speed(3_500_000_000, locale: en) == "3.5 GB/s")
        // German separates number and unit with a locale-specific space; check the structure.
        for (value, number, unit) in [(Int64(1_200_000), "1,2", "MB/s"), (3_500_000_000, "3,5", "GB/s")] {
            let text = TransferFormat.speed(value, locale: de)
            #expect(text.hasPrefix(number))
            #expect(text.hasSuffix(unit))
            #expect(!text.contains("."))
        }
    }

    @Test("Small speeds are never dashed and always per second", arguments: [Int64(1), 540, 999, 1_000, 1_500, 65_536])
    func smallSpeeds(value: Int64) {
        for locale in [en, de] {
            let text = TransferFormat.speed(value, locale: locale)
            #expect(text.hasSuffix("/s"))
            #expect(text != "–")
            #expect(text.first?.isNumber == true)
        }
    }

    @Test("Faster speeds never format as a smaller number of the same unit")
    func speedMonotonic() {
        #expect(TransferFormat.speed(2_000_000, locale: en) == "2 MB/s")
        #expect(TransferFormat.speed(20_000_000, locale: en) == "20 MB/s")
        #expect(TransferFormat.speed(200_000_000, locale: en) == "200 MB/s")
    }

    @Test("Compact speed", arguments: [
        (Int64(0), "0"), (999, "999"), (1_000, "1.0K"), (1_500, "1.5K"), (12_345, "12K"),
        (999_999, "1,000K"), (1_200_000, "1.2M"), (3_000_000_000, "3.0G"), (45_000_000_000, "45G"), (-5, "0"),
    ])
    func compactSpeed(value: Int64, expected: String) {
        #expect(TransferFormat.compactSpeed(value, locale: en) == expected)
    }

    @Test("Compact speed in German uses a comma")
    func compactSpeedGerman() {
        #expect(TransferFormat.compactSpeed(1_500, locale: de) == "1,5K")
        #expect(TransferFormat.compactSpeed(1_200_000, locale: de) == "1,2M")
    }

    // MARK: ETA and durations

    @Test("Unknown or invalid ETAs are infinite", arguments: [nil, -1, -0.001, .nan, .infinity, -.infinity] as [TimeInterval?])
    func etaUnknown(seconds: TimeInterval?) {
        #expect(TransferFormat.eta(seconds, locale: en) == "∞")
    }

    @Test("Sub-second ETAs", arguments: [0, 0.001, 0.4, 0.999] as [TimeInterval])
    func etaSubSecond(seconds: TimeInterval) {
        #expect(TransferFormat.eta(seconds, locale: en) == "< 1s")
    }

    @Test("ETAs show at most two units", arguments: [
        (1.0, "1s"), (59, "59s"), (61, "1m 1s"), (3_600, "1h"), (3_661, "1h 1m"), (86_400, "1d"), (90_061, "1d 1h"),
        (365.0 * 86_400, "365d"),
    ] as [(TimeInterval, String)])
    func etaUnits(seconds: TimeInterval, expected: String) {
        #expect(TransferFormat.eta(seconds, locale: en) == expected)
    }

    @Test("ETAs beyond a year say so")
    func etaOverAYear() {
        #expect(TransferFormat.eta(365 * 86_400 + 1, locale: en) == "> 1 year")
        #expect(TransferFormat.eta(1e12, locale: en) == "> 1 year")
    }

    @Test("German ETAs keep two units")
    func etaGerman() {
        let text = TransferFormat.eta(3_661, locale: de)
        #expect(text.hasPrefix("1h 1"))
        #expect(!text.contains("s"))
    }

    @Test("Durations round, clamp negatives, and honour the unit limit")
    func duration() {
        #expect(TransferFormat.duration(0, locale: en) == "0s")
        #expect(TransferFormat.duration(-5, locale: en) == "0s")
        #expect(TransferFormat.duration(59.6, locale: en) == "1m")
        #expect(TransferFormat.duration(3_661, locale: en, maximumUnits: 3) == "1h 1m 1s")
        #expect(TransferFormat.duration(90_061, locale: en, maximumUnits: 4) == "1d 1h 1m 1s")
        #expect(TransferFormat.duration(90_061, locale: en, maximumUnits: 1) == "1d")
    }

    // MARK: Ratio and percent

    @Test("Ratios", arguments: [
        (0.0, "0.00"), (1.5, "1.50"), (12.3456, "12.35"), (.infinity, "∞"), (-.infinity, "∞"), (.nan, "–"),
    ])
    func ratio(value: Double, expected: String) {
        #expect(TransferFormat.ratio(value, locale: en) == expected)
    }

    @Test("Ratios in German use a comma")
    func ratioGerman() {
        #expect(TransferFormat.ratio(1.5, locale: de) == "1,50")
        #expect(TransferFormat.ratio(.infinity, locale: de) == "∞")
    }

    @Test("Percentages clamp to 0…100", arguments: [
        (0.0, "0.0%"), (0.5, "50.0%"), (0.123, "12.3%"), (1.0, "100.0%"), (1.5, "100.0%"), (-1.0, "0.0%"),
    ])
    func percent(value: Double, expected: String) {
        #expect(TransferFormat.percent(value, locale: en) == expected)
    }

    @Test("Nearly complete never reads as 100%", arguments: [0.999, 0.9995, 0.9999, 0.99995, 0.99999, 0.999_999_9])
    func percentNearlyComplete(value: Double) {
        for digits in [0, 1, 2] {
            let text = TransferFormat.percent(value, locale: en, fractionDigits: digits)
            #expect(!text.hasPrefix("100"), "\(value) with \(digits) digits rendered \(text)")
        }
        #expect(!TransferFormat.percent(value, locale: de).hasPrefix("100"))
    }

    @Test("Percent keeps two digits just below completion")
    func percentPrecision() {
        #expect(TransferFormat.percent(0.9999, locale: en) == "99.99%")
        #expect(TransferFormat.percent(0.9995, locale: en) == "99.95%")
        #expect(TransferFormat.percent(0.996, locale: en, fractionDigits: 0) == "99%")
        #expect(TransferFormat.percent(0.994, locale: en, fractionDigits: 0) == "99%")
        #expect(TransferFormat.percent(0.5, locale: en, fractionDigits: 0) == "50%")
        let german = TransferFormat.percent(0.9999, locale: de)
        #expect(german.hasPrefix("99,99"))
        #expect(german.hasSuffix("%"))
    }

    // MARK: Limits, counts, sizes

    @Test("Zero or negative limits are unlimited")
    func limits() {
        #expect(TransferFormat.limit(0, locale: en) == "Unlimited")
        #expect(TransferFormat.limit(-1, locale: en) == "Unlimited")
        #expect(TransferFormat.limit(1_200_000, locale: en) == "1.2 MB/s")
    }

    @Test("Byte counts, counts, peers and files")
    func sizesAndCounts() {
        #expect(TransferFormat.bytes(1_500_000, locale: en) == "1.5 MB")
        #expect(TransferFormat.bytes(1_500_000, locale: de) == "1,5 MB")
        #expect(TransferFormat.bytes(0, locale: en).hasPrefix("0"))
        #expect(TransferFormat.count(1_234_567, locale: en) == "1,234,567")
        #expect(TransferFormat.count(1_234_567, locale: de) == "1.234.567")
        #expect(TransferFormat.peers(1) == "1 peer")
        #expect(TransferFormat.peers(0) == "0 peers")
        #expect(TransferFormat.peers(12) == "12 peers")
        #expect(TransferFormat.files(1) == "1 file")
        #expect(TransferFormat.files(3) == "3 files")
    }

    @Test("Missing dates")
    func dates() {
        #expect(TransferFormat.date(nil, locale: en) == "–")
        #expect(TransferFormat.relative(nil, locale: en) == "Never")
        #expect(TransferFormat.date(Sample.date(2024, 5, 6, 10), locale: en).contains("2024"))
    }
}
