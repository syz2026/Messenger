import Foundation

/// Converts Messages' `message.date` values into `Date`.
///
/// Apple stores these as a Core Data timestamp relative to 2001-01-01. Since
/// macOS 10.13 the value is in **nanoseconds**; older databases used seconds.
/// We disambiguate by magnitude.
public enum AppleDate {
    public static func date(fromRaw raw: Int64) -> Date {
        guard raw != 0 else { return Date(timeIntervalSinceReferenceDate: 0) }
        let seconds: Double
        if raw > 1_000_000_000_000 {  // ~> 1e12 ⇒ nanoseconds
            seconds = Double(raw) / 1_000_000_000.0
        } else {
            seconds = Double(raw)
        }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// Inverse of `date(fromRaw:)`, producing a nanosecond timestamp (useful for fixtures).
    public static func rawNanoseconds(from date: Date) -> Int64 {
        let ns = date.timeIntervalSinceReferenceDate * 1_000_000_000.0
        if ns >= Double(Int64.max) { return Int64.max }
        if ns <= Double(Int64.min) { return Int64.min }
        return Int64(ns)
    }
}
