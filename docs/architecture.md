# Architecture

```
┌──────────────────────────── SwiftUI views ─────────────────────────────┐
│ ToursView · TourDetailView · StopView · NearbyView · Player · Settings │
└───────────────▲─────────────────────────────────────────▲──────────────┘
                │ @Environment(AppModel)                  │ App Intents / notifications / lock screen
        ┌───────┴────────┐                                │
        │   AppModel     │ ◄──────────────────────────────┘   (@Observable, @MainActor, single source of truth)
        └─┬───────┬────┬─┘
          │       │    │
   AudioPlayer  Location  WalkingDirections          BundledContent  →  (phase 2) Firestore repository
   (AVPlayer)  (CoreLocation) (MapKit)                    │
          └───────┴────┴────────────── TourKit ◄───────────┘
                   models · AccessPolicy · GeofencePlanner · AudioFiles · TourProgress  (pure Swift)
```

## Layers

**TourKit** (`Packages/TourKit`) — everything that can be decided without a device: the content
model, "which stops may this listener play", "which 18 stops should the phone watch next", audio file
naming, progress. No UIKit, no Firebase. It is Swift 6 and builds on Linux, so it is tested in CI in seconds.
Keeping rules here (not in views) is what lets the iOS app and the web server agree.

**App** (`App/DCAudioTours`) — Swift 5 language mode for now (young codebase, fewer concurrency
diagnostics while it is being compiled for the first time); services are `@MainActor`, delegate callbacks
hop to the main actor. Move to Swift 6 mode once it builds clean.

## Access rules (must match the server)

`AccessPolicy` mirrors `isAudioAllowed` in the web repo's `server/app.js`:

1. Each tour's free preview stops are free: the first stop, or more where the catalog's `freePreviewStops` says
   so (Museums & Monuments: the first 3). A stop id that is a preview stop in any tour is free everywhere.
2. Every stop of a fully free tour is free. There is none now (`freeTourId` is `""`); the rule stays for older
   catalogs.
3. Otherwise the listener must own a tour that contains the stop, or the all-access pass.

Stops are shared between tours (area walks reuse themed-tour stops), so ownership is evaluated per
*stop id across tours*, exactly as the server does. If the server's rule changes, change `AccessPolicy` and its
tests in the same commit.

> The narration **text** is bundled for all tours (it is also in the web app's JS bundle today). The paid
> value is the audio; the text is not protected.

## Audio

- Stop files: `<stem>-<lang>.mp3`, where stems come from `Stop.audioKeys` (tour-prefixed first when a stop id
  is used by several tours, plain id as fallback). Sub-stop clips: `<stopId>-sub-<subId>[-directions]-<lang>.mp3`.
- `AudioPlayerService` tries each candidate URL in order — a 403/404 on the first falls through to the next.
- `AVAudioSession` category `.playback`, mode `.spokenAudio`; interruptions and headphone-unplug handled;
  Now Playing + remote commands (±15 s, scrub, rate, next/previous **stop**).

## Offline tour packs

*Built; not yet run on a device. The web app does not cache audio — offline is native-only.*

- **Plan (TourKit `OfflinePlanner`, pure, tested):** for a tour + language + entitlements, lists exactly the clips the
  listener may hear — each unlocked stop's narration (tour-prefixed file first, plain id as fallback) plus its sub-stop
  narration and directions clips. Locked stops contribute nothing; a tour that is not owned is "partial" and cannot be
  downloaded. Sizes are estimated from the narration text (`SizeEstimator`, calibrate `bytesPerSecond`); the real size is
  shown once downloaded. `AudioDownloadPlan.remaining(isComplete:)` is the resume logic.
- **Download (`OfflineStore`):** one background `URLSession` (fixed identifier, delegate, `sessionSendsLaunchEvents`);
  `OfflineAppDelegate` completes `handleEventsForBackgroundURLSession` and creating the store at launch reconnects to
  tasks that finished while the app was gone. Each task carries its pack/clip in `taskDescription`. Files are verified
  (non-zero, `Content-Length`), staged as `.part`, then moved into `Application Support/Audio/<lang>/` and marked
  `isExcludedFromBackup`; a file only exists under its final name once complete.
- **Failure rules (`OfflinePolicy`):** 5xx/408/429 and network errors retry with exponential backoff (max 5 per clip, resume
  data used when present); 404 on a candidate tries the next file name, 404 on the last skips the clip; **401/403 marks the
  pack "needs purchase or refresh" and is never retried**. Free space is checked before starting (estimate + slack).
- **Token:** every download request carries `?t=<token>` from `AppModel.offlineAudioToken` (a marked hook in
  `AppModel+Offline.swift`; it must return the same token as `audioURLs(for:)`).
- **Playback:** `AppModel.audioURLs(for:)` and `playSubStop` put local files *before* the streaming URLs; the player's
  existing candidate fallthrough therefore streams if a local file can't be read.
- **UI:** `OfflineControl` on the tour screen, `OfflineBadge` on stop rows, Settings ▸ Downloads (sizes, delete, delete
  all, cellular toggle, default Wi-Fi only). Cancel keeps finished clips so a later Download resumes.

## Arrival detection

iOS allows 20 monitored regions per app. `GeofencePlanner` picks the next ≤18 upcoming stops (route order) or
the nearest ones; `AppModel.replanGeofences()` re-targets them after each completed stop. Radius is clamped to
≥100 m (Apple's reliability guidance). Regions sit on **stops**, never on sub-stops — those are rooms inside
buildings, where GPS is unreliable and the data has no coordinates.

"Always" location is needed for background arrival alerts; the app asks for When-In-Use first and offers the
upgrade from Settings, after the listener has seen the value.

## Walking directions

Every stop has the coordinates of its Metro station (`stationLocation`) and its own (`location`), so any stop can
show a live Apple Maps walking route *from the station exit*. Neighborhood walks also route between consecutive
stops and draw the polylines on the tour map. The catalog's own leg times are street-grid estimates, shown only as
a fallback summary.

## Content pipeline

`metro-events/scripts/export-ios-content.mjs` → `catalog.json` + `content/<lang>.json` → bundled in the app
(phase 1) and seeded to Firestore (phase 2). One schema for both: see [firestore-schema.md](firestore-schema.md).

## Legal text and acceptance

`Content/legal.json` is generated by `scripts/export-legal.py` from the web repo (`src/i18n/locales/*.json`, keys
`app.tos_*` and `app.last_updated`, section order of `getTosSections()` in `TosModal.jsx`, version = `TOS_VERSION`).
The web is the only source: Terms = every web Terms section in order (incl. Apple App Store (iOS Users)); Privacy
Policy = the web's `tos_privacy` intro plus its 8 sub-sections. Regenerate with
`python3 scripts/export-legal.py ../metro-events` after the web text changes; `--check` fails if it is stale. The file
is decoded into TourKit's `LegalContent`; there is no draft or placeholder state.
`LegalAcceptance` (TourKit, pure Swift) stores the accepted version in UserDefaults under `tos_v2_accepted` as the
same `{accepted, acceptedAt, version}` JSON the web writes. The current version is `v2` (the rewritten Terms and
Privacy Policy), so earlier `v1` acceptances do not count; bump `LegalAcceptance.currentVersion` together with the
web's `TOS_VERSION` to ask everyone again (a test checks it matches legal.json).

In the app, `LegalConsent.shared` (observable) wraps it. A purchase screen shows `LegalGate()` (checkbox +
links that push the in-app Terms/Privacy screens) above the Buy buttons, which carry `.requiresLegalAcceptance()`
(`PurchaseSheet`). Restore Purchases and the web-restore flow are not gated.
