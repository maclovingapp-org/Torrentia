import Foundation

/// Locale-aware formatting for sizes, speeds, durations, ratios and ETAs.
///
/// Every function takes an explicit `Locale` so results are deterministic in tests; UI code
/// uses the default `.autoupdatingCurrent`.
public enum TransferFormat {

    public static func bytes(_ value: Int64, locale: Locale = .autoupdatingCurrent) -> String {
        value.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    /// Transfer speed such as "1.2 MB/s". Zero renders as an en dash so idle columns stay quiet.
    public static func speed(_ bytesPerSecond: Int64, locale: Locale = .autoupdatingCurrent, zeroAsDash: Bool = true) -> String {
        if bytesPerSecond <= 0 && zeroAsDash { return "–" }
        let amount: String
        if bytesPerSecond < 1000 {
            // Sub-kilobyte speeds stay in kB so columns stay narrow ("0.5 kB/s", not "540 bytes/s").
            let kb = Double(max(0, bytesPerSecond)) / 1000
            let number = kb.formatted(.number.precision(.fractionLength(bytesPerSecond <= 0 ? 0 : 1)).locale(locale))
            amount = String(localized: "\(number) kB", comment: "Kilobytes, as in 0.5 kB")
        } else {
            amount = bytesPerSecond.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
        }
        return String(localized: "\(amount)/s", comment: "Transfer speed, e.g. 1.2 MB/s")
    }

    /// Compact speed for tight spaces, e.g. "1.2M".
    public static func compactSpeed(_ bytesPerSecond: Int64, locale: Locale = .autoupdatingCurrent) -> String {
        let value = Double(max(0, bytesPerSecond))
        let units: [(Double, String)] = [(1e9, "G"), (1e6, "M"), (1e3, "K")]
        for (scale, suffix) in units where value >= scale {
            return (value / scale).formatted(.number.precision(.fractionLength(value / scale < 10 ? 1 : 0)).locale(locale)) + suffix
        }
        return value.formatted(.number.precision(.fractionLength(0)).locale(locale))
    }

    /// Time remaining. Returns "∞" for unknown ETAs while downloading.
    public static func eta(_ seconds: TimeInterval?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "∞" }
        if seconds < 1 { return String(localized: "< 1s") }
        // Beyond a year the estimate is meaningless; say so rather than printing "400d".
        if seconds > 365 * 86_400 { return String(localized: "> 1 year") }
        return duration(seconds, locale: locale, maximumUnits: 2)
    }

    public static func duration(_ seconds: TimeInterval, locale: Locale = .autoupdatingCurrent, maximumUnits: Int = 2) -> String {
        let clamped = max(0, seconds.rounded())
        let d = Duration.seconds(Int64(clamped))
        return d.formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .narrow,
                                   maximumUnitCount: maximumUnits).locale(locale))
    }

    public static func ratio(_ value: Double, locale: Locale = .autoupdatingCurrent) -> String {
        if value.isInfinite { return "∞" }
        if value.isNaN { return "–" }
        return value.formatted(.number.precision(.fractionLength(2)).locale(locale))
    }

    public static func percent(_ fraction: Double, locale: Locale = .autoupdatingCurrent, fractionDigits: Int = 1) -> String {
        let clamped = min(1, max(0, fraction))
        // Never show 100% for something that isn't complete.
        let digits = clamped < 1 && clamped > 0.999 ? 2 : fractionDigits
        let style: FloatingPointFormatStyle<Double>.Percent = .percent.precision(.fractionLength(digits)).locale(locale)
        // Rounding to nearest can still reach 100% (0.99999 at two digits, 0.996 at none);
        // round down in that case only.
        let scale = pow(10, Double(max(0, digits) + 2))
        if clamped < 1, (clamped * scale).rounded() >= scale {
            return clamped.formatted(style.rounded(rule: .down))
        }
        return clamped.formatted(style)
    }

    public static func torrents(_ count: Int) -> String {
        count == 1 ? String(localized: "1 torrent") : String(localized: "\(count) torrents")
    }

    public static func seeds(_ count: Int) -> String {
        count == 1 ? String(localized: "1 seed") : String(localized: "\(count) seeds")
    }

    /// Binary units for piece sizes, which are powers of two ("64 KiB").
    public static func pieceSize(_ bytes: Int, locale: Locale = .autoupdatingCurrent) -> String {
        Int64(bytes).formatted(.byteCount(style: .memory).locale(locale))
    }

    public static func peers(_ count: Int) -> String {
        count == 1 ? String(localized: "1 peer") : String(localized: "\(count) peers")
    }

    public static func files(_ count: Int) -> String {
        count == 1 ? String(localized: "1 file") : String(localized: "\(count) files")
    }

    public static func count(_ value: Int, locale: Locale = .autoupdatingCurrent) -> String {
        value.formatted(.number.locale(locale))
    }

    public static func date(_ date: Date?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let date else { return "–" }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
    }

    public static func relative(_ date: Date?, now: Date = Date(), locale: Locale = .autoupdatingCurrent) -> String {
        guard let date else { return String(localized: "Never") }
        return date.formatted(Date.RelativeFormatStyle(presentation: .named, unitsStyle: .abbreviated, locale: locale)
            .locale(locale))
    }

    /// Speed limit description; 0 means unlimited.
    public static func limit(_ bytesPerSecond: Int, locale: Locale = .autoupdatingCurrent) -> String {
        bytesPerSecond <= 0 ? String(localized: "Unlimited") : speed(Int64(bytesPerSecond), locale: locale)
    }
}
