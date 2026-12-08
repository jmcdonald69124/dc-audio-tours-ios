import Foundation
import Testing
@testable import TourKit

private func stops(_ n: Int, unlocated: Set<Int> = []) -> [Stop] {
    (0..<n).map { i in
        Stop(id: "s\(i)", order: i, contentKey: "t/s\(i)", station: "S",
             name: LocalizedText(["en": "Stop \(i)"]),
             location: unlocated.contains(i) ? nil : StopLocation(lat: 38.89 + Double(i) * 0.001, lon: -77.03))
    }
}

@Suite("Navigation format")
struct NavigationFormatTests {
    @Test func metricDistances() {
        #expect(NavigationFormat.distanceText(meters: 93, system: .metric) == "90 m")
        #expect(NavigationFormat.distanceText(meters: 12, system: .metric) == "10 m")
        #expect(NavigationFormat.distanceText(meters: 2, system: .metric) == "5 m")
        #expect(NavigationFormat.distanceText(meters: 996, system: .metric) == "1.0 km")
        #expect(NavigationFormat.distanceText(meters: 1234, system: .metric, decimalSeparator: ",") == "1,2 km")
        #expect(NavigationFormat.distanceText(meters: 12_400, system: .metric) == "12 km")
    }

    @Test func imperialDistances() {
        #expect(NavigationFormat.distanceText(meters: 90, system: .imperial) == "300 ft")
        #expect(NavigationFormat.distanceText(meters: 640, system: .imperial) == "0.4 mi")
        #expect(NavigationFormat.distanceText(meters: 3000, system: .imperial) == "1.9 mi")
    }

    @Test func badInputDoesNotCrash() {
        #expect(NavigationFormat.distanceText(meters: -5, system: .metric) == "0 m")
        #expect(NavigationFormat.distanceText(meters: .nan, system: .metric) == "0 m")
        #expect(NavigationFormat.walkingMinutes(meters: .infinity) == 1)
    }

    @Test func walkingMinutesRoundUpWithFloorOfOne() {
        #expect(NavigationFormat.walkingMinutes(meters: 1) == 1)
        #expect(NavigationFormat.walkingMinutes(meters: 80) == 1)
        #expect(NavigationFormat.walkingMinutes(meters: 81) == 2)
        #expect(NavigationFormat.walkingMinutes(meters: 800) == 10)
    }
}

@Suite("Next stop")
struct NextStopTests {
    @Test func firstUnfinishedStop() {
        let t = NextStop.resolve(stops: stops(4), completed: ["s0"])
        #expect(t?.stop.id == "s1")
        #expect(t?.number == 2 && t?.total == 4)
        #expect(t?.arrived == false && t?.isFinal == false)
    }

    @Test func resumeStopWinsOverOrder() {
        #expect(NextStop.resolve(stops: stops(4), completed: [], resumeStopId: "s2")?.stop.id == "s2")
    }

    @Test func targetWinsOverResume() {
        #expect(NextStop.resolve(stops: stops(4), completed: [], resumeStopId: "s2", targetStopId: "s3")?.stop.id == "s3")
    }

    @Test func arrivedWinsAndFlags() {
        let t = NextStop.resolve(stops: stops(3), completed: ["s0", "s1"], targetStopId: "s2", arrivedStopId: "s2")
        #expect(t?.arrived == true && t?.isFinal == true)
    }

    @Test func ignoresCompletedHints() {
        #expect(NextStop.resolve(stops: stops(3), completed: ["s1"], resumeStopId: "s1", arrivedStopId: "s1")?.stop.id == "s0")
    }

    @Test func skipsUnlocatedStops() {
        #expect(NextStop.resolve(stops: stops(3, unlocated: [0]), completed: [])?.stop.id == "s1")
        #expect(NextStop.resolve(stops: stops(1, unlocated: [0]), completed: []) == nil)
    }

    @Test func nilWhenFinished() {
        #expect(NextStop.resolve(stops: stops(2), completed: ["s0", "s1"]) == nil)
        #expect(NextStop.resolve(stops: [], completed: []) == nil)
    }
}

@Suite("Activity throttle")
struct ActivityThrottleTests {
    @Test func firstUpdateAlwaysPushes() {
        var t = ActivityUpdateThrottle()
        let r6876 = t.shouldPush(now: 0, stopId: "a", arrived: false, distance: 500)
        #expect(r6876)
    }

    @Test func holdsBackSmallOrFastChanges() {
        var t = ActivityUpdateThrottle()
        _ = t.shouldPush(now: 0, stopId: "a", arrived: false, distance: 500)
        let r3178 = t.shouldPush(now: 5, stopId: "a", arrived: false, distance: 400)
        #expect(!r3178)     // too soon
        let r1058 = t.shouldPush(now: 12, stopId: "a", arrived: false, distance: 490)
        #expect(!r1058)    // < 20 m
        let r1930 = t.shouldPush(now: 12, stopId: "a", arrived: false, distance: 470)
        #expect(r1930)     // >= 20 m after 10 s
        let r2548 = t.shouldPush(now: 15, stopId: "a", arrived: false, distance: 400)
        #expect(!r2548)    // new baseline is 470 @ 12
    }

    @Test func stopOrArrivalChangesPushImmediately() {
        var t = ActivityUpdateThrottle()
        _ = t.shouldPush(now: 0, stopId: "a", arrived: false, distance: 50)
        let r5597 = t.shouldPush(now: 1, stopId: "a", arrived: true, distance: 50)
        #expect(r5597)
        let r3094 = t.shouldPush(now: 2, stopId: "b", arrived: false, distance: 300)
        #expect(r3094)
    }

    @Test func firstFixAfterNoneIsPushed() {
        var t = ActivityUpdateThrottle()
        _ = t.shouldPush(now: 0, stopId: "a", arrived: false, distance: nil)
        let r1782 = t.shouldPush(now: 20, stopId: "a", arrived: false, distance: nil)
        #expect(!r1782)
        let r2039 = t.shouldPush(now: 20, stopId: "a", arrived: false, distance: 300)
        #expect(r2039)
    }

    @Test func resetForgetsHistory() {
        var t = ActivityUpdateThrottle()
        _ = t.shouldPush(now: 0, stopId: "a", arrived: false, distance: 100)
        t.reset()
        let r8756 = t.shouldPush(now: 1, stopId: "a", arrived: false, distance: 100)
        #expect(r8756)
    }
}

@Suite("Activity lifetime")
struct ActivityLifetimeTests {
    @Test func expiresAfterEightHours() {
        #expect(!ActivityLifetime.hasExpired(startedAt: 0, now: 8 * 3600 - 1))
        #expect(ActivityLifetime.hasExpired(startedAt: 0, now: 8 * 3600))
    }
}
