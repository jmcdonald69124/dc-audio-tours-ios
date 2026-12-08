import Foundation

// Pure logic behind the "Next stop in 90 m" Live Activity: which stop is next, how to show a distance and a
// walking time, how often to push an update, and when to give up. No ActivityKit here, so it is tested on Linux.

// MARK: - Distance and walking time

public enum NavigationFormat {
    public enum System: Sendable { case metric, imperial }

    /// Average strolling pace for a sightseeing walk (~4.8 km/h). Used for the "N min" estimate.
    public static let metersPerMinute: Double = 80

    /// Whole minutes to walk `meters`, rounded up, never less than 1. Negative or non-finite input counts as 1.
    public static func walkingMinutes(meters: Double) -> Int {
        guard meters.isFinite, meters > 0 else { return 1 }
        return max(1, Int((meters / metersPerMinute).rounded(.up)))
    }

    /// Short distance for a glanceable surface: "90 m", "1.2 km", "300 ft", "0.4 mi".
    /// Rounded coarsely on purpose (a lock screen should not flicker 93 → 91 → 88 m).
    /// `decimalSeparator` lets the caller localise "1.2" → "1,2".
    public static func distanceText(meters: Double, system: System, decimalSeparator: String = ".") -> String {
        let m = meters.isFinite ? max(0, meters) : 0
        switch system {
        case .metric:
            let rounded = roundedSmall(m)
            if rounded < 1000 { return "\(Int(rounded)) m" }
            return "\(decimalText(m / 1000, separator: decimalSeparator)) km"
        case .imperial:
            let feet = m * 3.280_839_895
            let rounded = roundedSmall(feet)
            if rounded < 1000 { return "\(Int(rounded)) ft" }
            return "\(decimalText(m / 1609.344, separator: decimalSeparator)) mi"
        }
    }

    /// 5-unit steps below 50, 10-unit steps above (never 0 for a positive input).
    private static func roundedSmall(_ value: Double) -> Double {
        if value <= 0 { return 0 }
        if value < 50 { return max(5, (value / 5).rounded() * 5) }
        return (value / 10).rounded() * 10
    }

    /// One decimal below 10, none from 10 up ("1.2", "12").
    private static func decimalText(_ value: Double, separator: String) -> String {
        if value >= 9.95 { return String(Int(value.rounded())) }
        let tenths = Int((value * 10).rounded())
        return "\(tenths / 10)\(separator)\(tenths % 10)"
    }
}

// MARK: - Which stop is next

/// The stop a Live Activity should point at.
public struct NextStopTarget: Equatable, Sendable {
    public let stop: Stop
    /// 1-based position in the tour ("stop 3 of 9").
    public let number: Int
    public let total: Int
    /// The listener is at this stop right now (geofence fired and the stop is not finished yet).
    public let arrived: Bool
    /// No other stop is left after this one.
    public let isFinal: Bool
}

public enum NextStop {
    /// Picks the stop to show. Precedence: the stop the listener just arrived at, a stop they asked to be
    /// guided to, the stop to resume at (`TourProgress.nextStop`), then the first unfinished stop.
    /// Stops without coordinates are skipped (nothing to measure to) unless they are the arrived stop.
    /// Returns nil when every stop is finished or none has a coordinate.
    public static func resolve(
        stops: [Stop], completed: Set<String>, resumeStopId: String? = nil,
        targetStopId: String? = nil, arrivedStopId: String? = nil
    ) -> NextStopTarget? {
        let ordered = stops.sorted { $0.order < $1.order }
        let open = ordered.filter { !completed.contains($0.id) }
        guard !open.isEmpty else { return nil }

        func target(_ stop: Stop, arrived: Bool) -> NextStopTarget {
            let index = ordered.firstIndex { $0.id == stop.id } ?? 0
            return NextStopTarget(
                stop: stop, number: index + 1, total: ordered.count, arrived: arrived,
                isFinal: open.count == 1 && open[0].id == stop.id)
        }

        if let id = arrivedStopId, let stop = open.first(where: { $0.id == id }) { return target(stop, arrived: true) }
        for id in [targetStopId, resumeStopId] {
            if let id, let stop = open.first(where: { $0.id == id && $0.location != nil }) { return target(stop, arrived: false) }
        }
        if let stop = open.first(where: { $0.location != nil }) { return target(stop, arrived: false) }
        return nil
    }
}

// MARK: - Update throttle and lifetime

/// Decides whether a new state is worth pushing to the Lock Screen. Routine distance changes are limited to
/// one push per `minInterval` seconds and only when the distance moved by `minDistanceChange` metres; a change
/// of stop or of the arrived flag is always pushed immediately.
public struct ActivityUpdateThrottle: Sendable {
    public var minInterval: TimeInterval
    public var minDistanceChange: Double

    private var lastTime: TimeInterval?
    private var lastDistance: Double?
    private var lastStopId: String?
    private var lastArrived = false

    public init(minInterval: TimeInterval = 10, minDistanceChange: Double = 20) {
        self.minInterval = minInterval; self.minDistanceChange = minDistanceChange
    }

    /// Returns true when the update should be pushed, and records it as the latest push.
    /// `now` is any monotonic clock in seconds (the caller passes `Date().timeIntervalSinceReferenceDate`).
    public mutating func shouldPush(now: TimeInterval, stopId: String, arrived: Bool, distance: Double?) -> Bool {
        let changedTarget = stopId != lastStopId || arrived != lastArrived
        var push = false
        if lastTime == nil || changedTarget {
            push = true
        } else if let lastTime, now - lastTime >= minInterval {
            switch (distance, lastDistance) {
            case let (new?, old?): push = abs(new - old) >= minDistanceChange
            case (nil, nil): push = false
            default: push = true        // first fix after none (or fix lost)
            }
        }
        if push {
            lastTime = now; lastDistance = distance; lastStopId = stopId; lastArrived = arrived
        }
        return push
    }

    public mutating func reset() {
        lastTime = nil; lastDistance = nil; lastStopId = nil; lastArrived = false
    }
}

public enum ActivityLifetime {
    /// iOS ends a Live Activity after 8 hours anyway; the app ends it first so the state is clean.
    public static let maxDuration: TimeInterval = 8 * 60 * 60

    public static func hasExpired(startedAt: TimeInterval, now: TimeInterval) -> Bool {
        now - startedAt >= maxDuration
    }
}
