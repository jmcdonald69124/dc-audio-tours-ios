import ActivityKit
import Foundation
import TourKit

/// Owns the "Next stop in 90 m" Live Activity (Lock Screen + Dynamic Island).
///
/// Lifecycle: starts when a tour is started or the listener asks for directions to a stop; is updated as the
/// phone moves (at most every ~10 s and only after ~20 m of change, see `ActivityUpdateThrottle`) and whenever
/// the next stop changes; ends on arrival at the final stop, when the tour finishes or is stopped, when the
/// listener turns the feature off, or after 8 hours. All decisions live in TourKit; this class only talks to
/// ActivityKit. Updates are local (no push), so no push entitlement or "frequent updates" key is needed.
@MainActor
final class LiveActivityService {
    /// UserDefaults key of the Settings toggle. `@AppStorage(LiveActivityService.defaultsKey)` binds to it.
    static let defaultsKey = "liveActivityEnabled"

    /// The Settings toggle; on unless the listener turned it off.
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) == nil || UserDefaults.standard.bool(forKey: defaultsKey)
    }

    /// iOS-level switch (Settings > DC Audio Tours > Live Activities, or Focus/low-power restrictions).
    static var systemAllows: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    private var activity: Activity<TourActivityAttributes>?
    private var throttle = ActivityUpdateThrottle()
    private var startedAt: TimeInterval?
    private var expiryTask: Task<Void, Never>?
    private var enablementTask: Task<Void, Never>?
    private var work: Task<Void, Never>?

    /// Stop the listener asked to be guided to, and the stop they have just reached (cleared when finished).
    private(set) var targetStopId: String?
    private(set) var arrivedStopId: String?

    /// True while an activity is on screen. The app keeps location running in the background only then.
    var isActive: Bool { activity != nil }

    init() {
        // If the listener switches Live Activities off in iOS Settings mid-walk, forget our handle.
        enablementTask = Task { [weak self] in
            for await enabled in ActivityAuthorizationInfo().activityEnablementUpdates where !enabled {
                self?.activity = nil
                self?.expiryTask?.cancel()
            }
        }
    }

    // MARK: Events from the app

    func noteTarget(stopId: String?) { targetStopId = stopId }
    func noteArrival(stopId: String?) { arrivedStopId = stopId }

    /// Re-attaches to an activity that outlived the app process (the app was relaunched mid-walk).
    /// Returns true when one was adopted for `tourId`; an orphan for another tour is ended.
    @discardableResult
    func adoptExisting(tourId: String?) -> Bool {
        guard activity == nil else { return true }
        for existing in Activity<TourActivityAttributes>.activities {
            if existing.attributes.tourId == tourId, activity == nil, Self.isEnabled {
                activity = existing
                startedAt = Date().timeIntervalSinceReferenceDate
                scheduleExpiry()
            } else {
                Task { await existing.end(nil, dismissalPolicy: .immediate) }
            }
        }
        return activity != nil
    }

    /// Pushes the current situation to the Lock Screen. With `start` it also creates the activity when none
    /// is running (tour started / navigation requested); without it, it only updates an existing one.
    func sync(
        tour: Tour, completed: Set<String>, resumeStopId: String?, user: Coordinate?,
        language: TourLanguage, start: Bool
    ) {
        guard Self.isEnabled, Self.systemAllows else { end(); return }

        if let id = targetStopId, completed.contains(id) { targetStopId = nil }
        if let id = arrivedStopId, completed.contains(id) { arrivedStopId = nil }

        guard let target = NextStop.resolve(
            stops: tour.stops, completed: completed, resumeStopId: resumeStopId,
            targetStopId: targetStopId, arrivedStopId: arrivedStopId)
        else { end(); return }          // every stop is finished

        if let current = activity, current.attributes.tourId != tour.id { end() }
        if activity == nil && !start { return }

        let now = Date().timeIntervalSinceReferenceDate
        if let startedAt, ActivityLifetime.hasExpired(startedAt: startedAt, now: now) { end(); return }

        let distance = user.flatMap { here in target.stop.location.map { here.distance(to: $0.coordinate) } }
        let state = Self.makeState(target: target, distance: distance, language: language)

        if activity == nil {
            let attributes = TourActivityAttributes(tourId: tour.id, tourTitle: tour.title[language])
            throttle.reset()
            _ = throttle.shouldPush(now: now, stopId: target.stop.id, arrived: target.arrived, distance: distance)
            guard request(attributes: attributes, state: state) else { return }
        } else if throttle.shouldPush(now: now, stopId: target.stop.id, arrived: target.arrived, distance: distance) {
            push(state)
        }

        // Reaching the last stop: leave the "arrived" card up for a few minutes, then dismiss it.
        if target.arrived && target.isFinal { end(finalState: state, lingerFor: 300) }
    }

    /// Ends the activity (tour stopped or finished, feature switched off, expiry). Safe to call repeatedly.
    func end(finalState: TourActivityAttributes.ContentState? = nil, lingerFor seconds: TimeInterval = 0) {
        expiryTask?.cancel(); expiryTask = nil
        startedAt = nil
        throttle.reset()
        targetStopId = nil
        arrivedStopId = nil
        guard let current = activity else { return }
        activity = nil
        let policy: ActivityUIDismissalPolicy = seconds > 0 ? .after(Date().addingTimeInterval(seconds)) : .immediate
        enqueue {
            await current.end(finalState.map { ActivityContent(state: $0, staleDate: nil) }, dismissalPolicy: policy)
        }
    }

    // MARK: ActivityKit

    private func request(attributes: TourActivityAttributes, state: TourActivityAttributes.ContentState) -> Bool {
        do {
            activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil)
            startedAt = Date().timeIntervalSinceReferenceDate
            scheduleExpiry()
            return true
        } catch {
            // Disabled by the user, too many activities already running, or the app is not in the foreground.
            activity = nil
            return false
        }
    }

    private func push(_ state: TourActivityAttributes.ContentState) {
        guard let current = activity else { return }
        enqueue { await current.update(ActivityContent(state: state, staleDate: nil)) }
    }

    /// ActivityKit calls are async; chaining them keeps an `end` from overtaking an earlier `update`.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = work
        work = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ActivityLifetime.maxDuration))
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }

    // MARK: State

    static func makeState(target: NextStopTarget, distance: Double?, language: TourLanguage) -> TourActivityAttributes.ContentState {
        let locale = Locale(identifier: language.localeIdentifier)
        let system: NavigationFormat.System
        switch Locale.current.measurementSystem {
        case .us, .uk: system = .imperial
        default: system = .metric
        }
        return TourActivityAttributes.ContentState(
            nextStopName: target.stop.name[language],
            distanceMeters: distance.map { Int($0.rounded()) },
            distanceText: distance.map {
                NavigationFormat.distanceText(meters: $0, system: system, decimalSeparator: locale.decimalSeparator ?? ".")
            },
            walkingMinutes: distance.map { NavigationFormat.walkingMinutes(meters: $0) },
            stopNumber: target.number,
            stopCount: target.total,
            arrived: target.arrived,
            languageCode: language.localeIdentifier)
    }
}
