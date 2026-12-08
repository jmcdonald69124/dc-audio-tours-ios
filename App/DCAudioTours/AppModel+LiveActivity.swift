import Foundation
import SwiftUI
import TourKit

/// Glue between the app's tour state and `LiveActivityService`. Kept out of AppModel.swift so the hooks there
/// stay one-liners.
extension AppModel {
    /// Recomputes the Lock Screen card from the active tour's progress and the latest location.
    /// `start` creates the activity if there is none (tour started, navigation requested).
    func updateLiveActivity(start: Bool = false) {
        guard let tour = activeTourId.flatMap(tour(id:)) else {
            liveActivity.end()
            location.setLiveTracking(false)
            return
        }
        let tourProgress = progress[tour.id]
        liveActivity.sync(
            tour: tour,
            completed: tourProgress?.completedStopIds ?? [],
            resumeStopId: tourProgress?.nextStop(in: tour)?.id,
            user: location.coordinate,
            language: language,
            start: start)
        // Distance only stays fresh with the screen locked if location keeps running in the background,
        // so that is on exactly while an activity is on screen.
        location.setLiveTracking(liveActivity.isActive)
    }

    /// The listener reached a stop (geofence). Shows "You've arrived" until the stop is finished.
    func liveActivityArrived(stopId: String) {
        liveActivity.noteArrival(stopId: stopId)
        updateLiveActivity()
    }

    /// "Open in Apple Maps" was tapped for a stop: guide to it on the Lock Screen too.
    /// Finds the stop by its coordinate (the card only knows where it is going), preferring the active tour.
    func beginNavigation(to coordinate: Coordinate) {
        guard let catalog else { return }
        func isThere(_ stop: Stop) -> Bool {
            guard let c = stop.location?.coordinate else { return false }
            return abs(c.lat - coordinate.lat) < 0.000_01 && abs(c.lon - coordinate.lon) < 0.000_01
        }
        var found: Tour?
        if let active = activeTourId.flatMap(tour(id:)), active.stops.contains(where: isThere) {
            found = active
        } else if let area = catalog.tours.first(where: { $0.kind == .area && $0.stops.contains(where: isThere) }) {
            found = area
        } else {
            found = catalog.tours.first(where: { $0.stops.contains(where: isThere) })
        }
        let tour = found
        guard let tour, let stop = tour.stops.first(where: isThere) else { return }
        if activeTourId != tour.id { startTour(tour) }
        liveActivity.noteTarget(stopId: stop.id)
        updateLiveActivity(start: true)
    }

    /// Ends the walk: forget the active tour, stop watching stops, take the card off the Lock Screen.
    func stopTour() {
        liveActivity.end()
        location.setLiveTracking(false)
        location.stopMonitoring()
        clearActiveTour()
    }

    /// The Settings toggle changed.
    func liveActivityPreferenceChanged() {
        if LiveActivityService.isEnabled {
            updateLiveActivity(start: activeTourId != nil)
        } else {
            liveActivity.end()
            location.setLiveTracking(false)
        }
    }

    /// At launch: re-attach to (or clean up) an activity left over from before the app was relaunched.
    func restoreLiveActivity() {
        if liveActivity.adoptExisting(tourId: activeTourId) {
            updateLiveActivity()
        }
    }
}
