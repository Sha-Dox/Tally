import Foundation

/// How fast a plan limit is filling. 1× is the steady pace that reaches 100%
/// right at the reset; 2× would fill the limit in half its window.
struct LimitPace: Equatable {
    struct Reading: Equatable {
        var at: Date
        var percent: Double
    }

    /// Multiple of the steady pace.
    var multiple: Double
    /// When the limit reaches 100% at this pace, if that's before it resets.
    var fullAt: Date?

    var isIdle: Bool { multiple < 0.05 }

    static func window(for id: String) -> TimeInterval? {
        if id == "five_hour" { return 5 * 3600 }
        if id.hasPrefix("seven_day") { return 7 * 86400 }
        return nil
    }

    /// How far back "current" reaches: 30 minutes of a 5-hour window, about
    /// 17 hours of a week.
    static func lookback(for window: TimeInterval) -> TimeInterval { window / 10 }

    /// The rate comes from the readings over the lookback once they span a
    /// third of it, and until then from the average since the window opened.
    /// Nil when there's too little to go on, or the limit is full.
    init?(percent: Double, resetsAt: Date?, window: TimeInterval, readings: [Reading], now: Date) {
        guard let resetsAt, resetsAt > now, percent < 100 else { return nil }
        let lookback = Self.lookback(for: window)
        let minimumSpan = lookback / 3
        let recent = readings.filter { now.timeIntervalSince($0.at) <= lookback && $0.at <= now }
        let rate: Double // percent per second
        if let first = recent.first, let last = recent.last, last.at.timeIntervalSince(first.at) >= minimumSpan {
            rate = max(0, last.percent - first.percent) / last.at.timeIntervalSince(first.at)
        } else {
            let elapsed = window - resetsAt.timeIntervalSince(now)
            guard elapsed >= minimumSpan else { return nil }
            rate = max(0, percent) / elapsed
        }
        multiple = rate / (100 / window)
        if rate > 0 {
            let full = now.addingTimeInterval((100 - percent) / rate)
            fullAt = full < resetsAt ? full : nil
        }
    }
}
