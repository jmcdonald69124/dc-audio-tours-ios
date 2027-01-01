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
| Purchases | StoreKit 2 + server verification | **Built, not yet run** — see [Purchases](#purchases-storekit-2) |
| Account | Sign in with Apple + Firebase Auth | One entitlement across web and iOS |
| Offline packs | background `URLSession` | **Built, not yet run.** Underground stretches and weak signal; the commute use case. Per tour and language, Wi-Fi only by default. The web app does not cache audio, so this is native-only. See architecture.md |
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

## Purchases (StoreKit 2)

**State: built, compiles in CI, not yet run on a simulator or device.** Nothing below has been exercised with a real
StoreKit session.

### How it works

- Products are non-consumables with ids `com.fettink.dcaudiotours.all` ($19.99, every paid tour),
  `…starter` ($6.99, oddities + food-markets) and `…tour.<tourId, '-' → '_'>` ($3.99, every paid tour including the
  7 area tours, and Museums & Monuments, which was free until January 2027). Every tour is now sold.
- `Packages/TourKit/Sources/TourKit/Products.swift` (`ProductCatalog`, unit-tested) decodes the bundled
  `Resources/Content/products.json` (`{"bundleId","products":[{"id","kind","tourIds","usdCents"}]}`, written by the
  web repo's export script — **not in the bundle yet**) and turns owned product ids into `Entitlements`. If the file is
  missing the ids are derived from the tour catalog.
- `Services/StoreService.swift` loads `Product`s, buys, finishes transactions, listens to `Transaction.updates`,
  rebuilds the owned set from `Transaction.currentEntitlements` at launch/foreground (revoked/expired ignored), and
  restores via `AppStore.sync()`. Entitlements come from StoreKit locally, so the UI unlocks offline.
- The verified transactions' JWS are POSTed to `{AudioBaseURL}/api/apple/verify` (same base URL as audio, the
  `AudioBaseURL` Info.plist key); the returned token is kept in the **Keychain** and appended to audio URLs as `?t=`.
  Offline/server errors are not fatal: the exchange is retried at launch, on every foreground and after each purchase.
- UI: `Views/PurchaseSheet.swift` (price from `product.displayPrice`, this tour / Starter / All-access with "Best value",
  Restore Purchases, loading + error states, one-time-purchase disclosure, Terms/Privacy agreement), opened from the
  locked stop card, the tour page ("Unlock all stops") and tied into `AppModel.presentPurchase(for:)`. Settings has
  Restore Purchases and Terms & Privacy (in-app screens, `LegalSettingsSection`). The purchase sheet has a Terms/Privacy
  agreement checkbox above the Buy buttons (`LegalGate`, `.requiresLegalAcceptance()`).
- The Settings ▸ Developer "Unlock all tours" switch still works (it has no token, so paid audio will still be refused by
  the real server).

### Restoring purchases

Two sources, merged: **what the listener owns = StoreKit-owned ∪ web-owned.**

- **From the Apple Account (StoreKit):** "Restore Purchases" (purchase sheet and Settings ▸ Purchases) calls
  `AppStore.sync()`, rebuilds the owned set from `Transaction.currentEntitlements` and re-sends it to
  `POST /api/apple/verify`. Also automatic at launch and foreground.
- **From the website (Stripe):** "Bought on the website? Restore with your email" (purchase sheet) and Settings ▸
  Purchases ▸ "Restore from website purchase" open `Views/RestoreWebPurchaseView.swift`: enter the email used at
  checkout → `POST /api/tour/restore/request {email, lang}` emails a 6-digit code (valid 10 minutes; the server never
  says whether purchases exist) → enter the code → `POST /api/tour/restore/confirm {email, code, token}` returns
  `{ok, tourIds, token}`. The success screen lists the unlocked tours by name. "Resend code" has a 30-second cooldown.
  Errors shown: invalid email (400), wrong/expired code (401), too many attempts (429), offline, server error.
  Client code: `Services/RestoreByEmailService.swift`; pure helpers (email validation, code sanitising, cooldown,
  entitlement merge, owned summary) are in `TourKit/WebRestore.swift` with unit tests.
- **Merging design:** the audio token (Keychain) is accumulated server-side, so every call sends the current token
  and stores the returned one. The tours returned by `confirm` are kept in UserDefaults (`store.webTourIds.v1`; not
  secret) and unioned with StoreKit's result in `StoreService.recomputeEntitlements()`. StoreKit refreshes only
  replace the StoreKit half, so they can never remove web tours. When every Apple purchase is revoked the token is
  deleted only if there are no web tours too. The `/api/apple/verify` response is deliberately *not* fed into the
  web set (its accumulated ids could include since-refunded Apple tours). Limitation: a refunded Apple purchase may
  still be in a token that was merged with web purchases, until the token is replaced.
- Settings ▸ Purchases footer shows "All tours unlocked" or "N tours unlocked" from the union.

### Manual steps for the owner

1. Enrol in the Apple Developer Program; register bundle id `com.fettink.dcaudiotours`; set `DEVELOPMENT_TEAM`.
2. App Store Connect: create the app, accept the **Paid Applications** agreement and complete banking/tax.
3. Create the 21 non-consumable in-app purchases with exactly these product ids and prices (Tier ≈ $19.99 / $6.99 / $3.99):
   `….all`, `….starter` and one `….tour.<id>` per paid tour (see `App/DCAudioTours/Products.storekit` for the full list;
   regenerate with `python3 scripts/make-storekit-config.py`). Add display names, descriptions and a review screenshot.
4. Create a **Sandbox Apple Account** (App Store Connect ▸ Users and Access ▸ Sandbox).
5. Server: set the Apple/StoreKit env vars described by the web repo (bundle id, App Store root certs / issuer keys),
   so `/api/apple/verify` stops returning 503.
6. Add the exported `products.json` to `App/DCAudioTours/Resources/Content/` (web repo: `export-ios-content`).
7. Add the privacy policy URL in App Store Connect (the in-app text is `Content/legal.json`).

### Testing recipe

- **Simulator, no Apple account:** `xcodegen generate`, open the project, run the `DCAudioTours` scheme (it uses
  `Products.storekit` via `storeKitConfiguration`). Open a locked stop → Unlock this tour → Buy. Use
  Xcode ▸ Debug ▸ StoreKit ▸ Manage Transactions to refund/revoke and watch the stop re-lock. The token exchange needs the
  server to accept the local test JWS (it will not; expect locked audio but unlocked UI) — verify the exchange with a
  sandbox build.
- **Sandbox on a device:** remove the StoreKit configuration from the scheme (Edit Scheme ▸ Run ▸ Options ▸ StoreKit
  Configuration ▸ None), sign in to the sandbox account under Settings ▸ App Store ▸ Sandbox Account, buy, then check the
  audio plays and that Restore Purchases works after deleting and reinstalling the app.
- **Restore from website (needs the web server's `/api/tour/restore/*` endpoints):** buy a tour on dcaudiotours.com
  with a test email, then in the app open Settings ▸ Purchases ▸ Restore from website purchase (or the purchase
  sheet link), request a code, enter it, and confirm the tour is listed and its stops unlock and play. Also check:
  a wrong code shows the invalid/expired message; repeated requests show "too many attempts"; airplane mode shows the
  offline message; resend is disabled for 30 s; relaunch the app and the web tours are still unlocked (also offline);
  then buy/revoke an Apple purchase and confirm the web tours stay unlocked.
