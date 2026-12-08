# iOS feature plan

Principle from the product: **used mostly on a phone, on the move.** Features are chosen for one-handed,
glanceable, low-attention use — and for things a mobile web page cannot do.

## Phase 1 — foundation (this repo today)

| Feature | API | Why it matters | State |
|---|---|---|---|
| Lock-screen narration + controls | AVAudioSession `.spokenAudio`, `MPNowPlayingInfoCenter`, `MPRemoteCommandCenter` | Walk with the phone in a pocket | Compiles; not yet run |
| Arrival alerts | `CLCircularRegion` monitoring, `UNUserNotificationCenter` | Right stop, right moment, no GPS polling | Compiles; not yet run |
| Walking routes from every Metro exit | `MKDirections` `.walking` | Replaces estimates and the public OSRM demo server | Compiles; not yet run |
| Tour maps with real routes | SwiftUI `Map`, `MapPolyline` | Orientation | Compiles; not yet run |
| Resume by voice / Spotlight | App Intents, Core Spotlight | "Resume my tour" with no setup | Compiles; not yet run |
| Accessibility | Dynamic Type, VoiceOver labels, adjustable scrubber | Wide audience, 8 languages | Compiles; not yet run |
| Haptics | `sensoryFeedback`, `UINotificationFeedbackGenerator` | Arrival you can feel | Compiles; not yet run |
| Privacy manifest | `PrivacyInfo.xcprivacy` | Required for submission | Done |

## Phase 2 — paid, offline, glanceable

| Feature | API | Notes |
|---|---|---|
| Purchases | StoreKit 2 + server verification | See backend-requirements.md #2–3 |
| Account | Sign in with Apple + Firebase Auth | One entitlement across web and iOS |
| Offline packs | background `URLSession` | Underground stretches and weak signal; the commute use case |
| Live Activity / Dynamic Island | ActivityKit | "Next stop: 90 m" on the lock screen. **Built; not yet run** (see below) |
| UI localization | String Catalog | Port the web app's `locales/*.json`; tour content already has 8 languages |
| Firestore content | Firebase iOS SDK | Replace `BundledContent`; offline persistence is built in |

### Live Activity

Built, not yet run. Pieces: `App/Shared/TourActivityAttributes.swift` (data contract, in both targets),
`App/DCAudioToursLiveActivity/` (widget extension UI), `Services/LiveActivityService.swift` + `AppModel+LiveActivity.swift`
(lifecycle), `TourKit/LiveActivityLogic.swift` (next-stop choice, distance/ETA text, throttle, 8 h limit; unit-tested).

- Starts on `startTour` and on "Open in Apple Maps" (`beginNavigation`); `AppModel.stopTour()` ends it.
- Updates only when the stop changes, arrival fires, or after >=10 s **and** >=20 m of change. Local updates only: no push
  token, no `NSSupportsLiveActivitiesFrequentUpdates`.
- Needs the `location` background mode so distance keeps updating with the screen locked; `LocationService.setLiveTracking`
  turns background updates on only while an activity is showing. Expect App Review to ask why.
- Labels use the app's language (not the phone's): the state carries `languageCode` and the widget forces that locale.
- To verify on a device: Settings toggle on/off, iOS-level Live Activities off, lock screen text in each language,
  compact/minimal island, arrival at final stop, relaunch mid-walk (activity is re-adopted), 8 h expiry.

## Phase 3 — expansion

| Feature | API | Notes |
|---|---|---|
| Events near your station | Firestore + geohash | The reason to open the app on days you aren't touring |
| Home-screen widget | WidgetKit | Next train + tonight's event |
| Apple Watch | watchOS | Haptic turn cues; remote for playback |
| CarPlay | CarPlay audio | Requires an Apple-approved entitlement; useful for day-trip drives |
| Shareable stops | Universal Links | Needs an `apple-app-site-association` on dcaudiotours.com |

## Deliberately not planned

- **Geofencing sub-stops.** They're rooms and exhibits inside buildings; GPS indoors is unreliable and the catalog has
  no coordinates for them. They stay as an in-stop list with their own audio.
- **Bundling the 600 MB of audio.** Stream, and download per tour for offline.
- **Android parity.** The web app covers it for now.
