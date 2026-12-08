import Foundation
import TourKit

/// Glue between the catalog/entitlements (owned by AppModel) and the offline downloader (OfflineStore).
extension AppModel {
    /// HOOK — the audio entitlement token for the download requests (`?t=<token>` on every /audio request).
    ///
    /// Intentionally returns nil here: the StoreKit work owns the token (`StoreService.audioToken`). When that lands,
    /// this should read exactly the same value `audioURLs(for:)` uses, i.e. `store.audioToken`.
    var offlineAudioToken: String? { nil }

    /// Wires the store to the catalog and starts reconnecting to downloads that survived a relaunch.
    func configureOffline() {
        offline.tokenProvider = { [weak self] in self?.offlineAudioToken }
        offline.planProvider = { [weak self] tourId, language in
            guard let self, let tour = self.tour(id: tourId) else { return nil }
            return self.offlinePlan(for: tour, language: language)
        }
        Task { await offline.reconcile() }
    }

    /// What may be saved for this tour in `language`, for the listener as they are *now*.
    /// Uses the real entitlements, not the DEBUG "unlock all" switch: the server enforces the real ones.
    func offlinePlan(for tour: Tour, language: TourLanguage) -> AudioDownloadPlan? {
        guard let policy else { return nil }
        let text = language == self.language ? content : (try? BundledContent.content(for: language))
        return OfflinePlanner.plan(tour: tour, language: language, policy: policy, entitlements: entitlements, content: text)
    }

    func offlineState(for tour: Tour) -> OfflinePackState {
        offline.state(tourId: tour.id, language: language)
    }

    func downloadForOffline(_ tour: Tour) {
        guard let plan = offlinePlan(for: tour, language: language) else { return }
        offline.download(plan: plan)
    }

    func cancelOfflineDownload(_ tour: Tour) {
        offline.cancel(tourId: tour.id, language: language)
    }

    func removeOfflineDownload(_ tour: Tour) {
        offline.remove(tourId: tour.id, language: language)
    }

    /// True if this stop's narration is saved on the device in the current language.
    func isAvailableOffline(_ stop: Stop) -> Bool {
        offline.hasLocal(files: AudioFiles.stopFiles(for: stop, language: language), language: language)
    }
}
