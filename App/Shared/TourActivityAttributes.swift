import ActivityKit
import Foundation

/// The Live Activity's data contract. This file is compiled into BOTH the app (which starts and updates the
/// activity) and the DCAudioToursLiveActivity widget extension (which draws it), so it must not import
/// anything from the app or from TourKit. Keep the encoded size well under ActivityKit's 4 KB limit.
struct TourActivityAttributes: ActivityAttributes {
    /// Dynamic part: changes while the listener walks.
    struct ContentState: Codable, Hashable {
        /// Name of the stop being walked to, already in the listener's chosen language.
        var nextStopName: String
        /// Straight-line distance to that stop in metres; nil until the phone has a location fix.
        var distanceMeters: Int?
        /// Pre-formatted distance for display ("90 m", "0.3 mi") in the app's language and units.
        var distanceText: String?
        /// Estimated walking time in whole minutes; nil without a fix.
        var walkingMinutes: Int?
        /// 1-based position of the stop in the tour, and the number of stops.
        var stopNumber: Int
        var stopCount: Int
        /// True once the listener is at the stop (geofence fired).
        var arrived: Bool
        /// App language code (en, es, fr, de, ja, ko, zh-Hans, pt-BR). The widget uses it to localise its own
        /// labels in the language chosen inside the app rather than the phone's.
        var languageCode: String
    }

    /// Fixed for the life of the activity.
    var tourId: String
    var tourTitle: String
}
