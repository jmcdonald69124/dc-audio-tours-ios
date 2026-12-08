import Foundation

// Pure logic for offline tour packs: which audio files a listener may download for a tour,
// how big that is likely to be, what is already on disk, and how failures are handled.
// The iOS app (OfflineStore) does the networking and file I/O; every decision lives here so it is tested on Linux.

/// One downloadable clip. `candidates` are file names in preference order (tour-prefixed first, plain id as
/// fallback — see `AudioFiles.stopFiles`); the downloader tries them in order, the player does the same on disk.
public struct AudioDownloadItem: Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case stop, subStopNarration, subStopDirections }

    public let id: String
    public let kind: Kind
    public let stopId: String
    public let candidates: [String]
    public let estimatedBytes: Int64

    public init(id: String, kind: Kind, stopId: String, candidates: [String], estimatedBytes: Int64) {
        self.id = id; self.kind = kind; self.stopId = stopId; self.candidates = candidates; self.estimatedBytes = estimatedBytes
    }

    /// The file the server most likely has.
    public var primaryFile: String { candidates[0] }
}

/// Everything to download for one tour in one language, for one listener.
public struct AudioDownloadPlan: Hashable, Sendable {
    public let tourId: String
    public let language: TourLanguage
    public let items: [AudioDownloadItem]
    /// Stops the listener may not hear (so none of their audio is planned). Empty for a free or owned tour.
    public let lockedStopIds: [String]

    public init(tourId: String, language: TourLanguage, items: [AudioDownloadItem], lockedStopIds: [String]) {
        self.tourId = tourId; self.language = language; self.items = items; self.lockedStopIds = lockedStopIds
    }

    public var estimatedBytes: Int64 { items.reduce(0) { $0 + $1.estimatedBytes } }
    public var fileCount: Int { items.count }
    /// True when part of the tour is locked: the whole tour can't be saved without a purchase.
    public var isPartial: Bool { !lockedStopIds.isEmpty }

    /// Items with no complete file yet. `isComplete` answers for one file *name* (exists, non-empty, verified).
    /// An item is done as soon as any of its candidate files is complete.
    public func remaining(isComplete: (String) -> Bool) -> [AudioDownloadItem] {
        items.filter { item in !item.candidates.contains(where: isComplete) }
    }

    public func remainingBytes(isComplete: (String) -> Bool) -> Int64 {
        remaining(isComplete: isComplete).reduce(0) { $0 + $1.estimatedBytes }
    }

    /// Fraction of *items* that are complete, 0...1 (1 for an empty plan).
    public func fractionComplete(isComplete: (String) -> Bool) -> Double {
        guard !items.isEmpty else { return 1 }
        return Double(items.count - remaining(isComplete: isComplete).count) / Double(items.count)
    }
}

public enum OfflinePlanner {
    /// Lists exactly the clips the listener is allowed to hear on `tour`: each unlocked stop's narration plus its
    /// sub-stop narration and directions clips. Locked stops contribute nothing (and are reported).
    ///
    /// When `content` is given, sub-stop clips are planned only where the app shows text for them
    /// (the UI offers a clip only when its text is non-empty); without it every catalogued sub-stop is planned.
    public static func plan(
        tour: Tour, language: TourLanguage, policy: AccessPolicy, entitlements: Entitlements,
        content: LanguageContent? = nil
    ) -> AudioDownloadPlan {
        var items: [AudioDownloadItem] = []
        var locked: [String] = []
        var seenPrimaries = Set<String>()

        func append(_ item: AudioDownloadItem) {
            if seenPrimaries.insert(item.primaryFile).inserted { items.append(item) }
        }

        for stop in tour.stops {
            guard policy.access(to: stop, entitlements: entitlements).isUnlocked else {
                locked.append(stop.id)
                continue
            }
            let text = content?.content(for: stop)
            let files = AudioFiles.stopFiles(for: stop, language: language)
            if !files.isEmpty {
                append(AudioDownloadItem(
                    id: "stop:\(stop.id)", kind: .stop, stopId: stop.id, candidates: files,
                    estimatedBytes: SizeEstimator.bytes(characters: text?.narration.count, language: language)))
            }
            for sub in stop.subStops {
                let subText = text?.subStops.first { $0.id == sub.id }
                // With content: plan a clip only if its text exists. Without: plan both.
                let wantsNarration = content == nil || (subText?.narration.isEmpty == false)
                let wantsDirections = content == nil || (subText?.directions.isEmpty == false)
                if wantsDirections {
                    append(AudioDownloadItem(
                        id: "sub-d:\(stop.id):\(sub.id)", kind: .subStopDirections, stopId: stop.id,
                        candidates: [AudioFiles.subStopDirections(stopId: stop.id, subStopId: sub.id, language: language)],
                        estimatedBytes: SizeEstimator.bytes(characters: subText?.directions.count, language: language)))
                }
                if wantsNarration {
                    append(AudioDownloadItem(
                        id: "sub-n:\(stop.id):\(sub.id)", kind: .subStopNarration, stopId: stop.id,
                        candidates: [AudioFiles.subStopNarration(stopId: stop.id, subStopId: sub.id, language: language)],
                        estimatedBytes: SizeEstimator.bytes(characters: subText?.narration.count, language: language)))
                }
            }
        }
        return AudioDownloadPlan(tourId: tour.id, language: language, items: items, lockedStopIds: locked)
    }
}

/// Rough clip size from the narration text, shown *before* a download starts. After the download the app shows
/// the real size on disk. Constants are estimates: calibrate `bytesPerSecond` against the real MP3s.
public enum SizeEstimator {
    /// Assumed encoding rate: 128 kbps ≈ 16 KB/s. (Adjust if the generated MP3s are a different bitrate.)
    public static let bytesPerSecond: Double = 16_000
    /// Used when no text is available: the observed average of the current library (~600 MB over 952 files).
    public static let fallbackBytes: Int64 = 630_000

    /// Spoken characters per second at a natural narration pace.
    public static func charactersPerSecond(_ language: TourLanguage) -> Double {
        switch language {
        case .en, .es, .fr, .de, .pt: 15
        case .ja: 7.5
        case .ko: 8
        case .zh: 5.5
        }
    }

    public static func bytes(characters: Int?, language: TourLanguage) -> Int64 {
        guard let characters, characters > 0 else { return fallbackBytes }
        return Int64((Double(characters) / charactersPerSecond(language) * bytesPerSecond).rounded())
    }
}

/// What to do with one HTTP response while downloading a clip.
public enum DownloadAction: Equatable, Sendable {
    /// Keep the file (subject to the integrity check).
    case accept
    /// This candidate file doesn't exist or isn't allowed; try the next file name.
    case tryNextCandidate
    /// 401/403 on the last candidate: the audio token is missing, expired or doesn't cover this stop.
    /// Never retried automatically — the listener must purchase or refresh.
    case needsPurchase
    /// 404 on the last candidate: the server has no such clip. Skip it; it must not block the pack.
    case missingOnServer
    /// Transient (408, 429, 5xx): retry with backoff.
    case retry
    /// Anything else unexpected.
    case fail
}

public enum OfflinePolicy {
    public static let maxAttempts = 5

    public static func action(forStatus status: Int, hasMoreCandidates: Bool) -> DownloadAction {
        switch status {
        case 200, 206:
            return .accept
        case 401, 403:
            return hasMoreCandidates ? .tryNextCandidate : .needsPurchase
        case 404, 410:
            return hasMoreCandidates ? .tryNextCandidate : .missingOnServer
        case 408, 429, 500...599:
            return .retry
        default:
            return .fail
        }
    }

    /// Exponential backoff before retry number `attempt` (1-based): 2, 4, 8, 16… seconds, capped.
    public static func retryDelay(attempt: Int, base: TimeInterval = 2, cap: TimeInterval = 120) -> TimeInterval {
        let exponent = Double(max(0, min(attempt - 1, 20)))
        return min(cap, base * pow(2, exponent))
    }

    /// Downloaded bytes are intact when non-empty and equal to the announced length (when the server announced one).
    public static func isIntact(actualBytes: Int64, expectedBytes: Int64?) -> Bool {
        guard actualBytes > 0 else { return false }
        if let expectedBytes, expectedBytes > 0 { return actualBytes == expectedBytes }
        return true
    }

    /// Free space to require before starting: the estimate plus 15 % slack, never less than 50 MB headroom for the system.
    public static func requiredFreeSpace(forEstimatedBytes bytes: Int64) -> Int64 {
        let slack = max(bytes / 7, 0)
        return bytes + slack + 50_000_000
    }

    public static func hasEnoughSpace(available: Int64?, estimatedBytes: Int64) -> Bool {
        // If the system can't tell us, don't block the download.
        guard let available else { return true }
        return available >= requiredFreeSpace(forEstimatedBytes: estimatedBytes)
    }

    /// Where a clip lives relative to Application Support: `Audio/<lang>/<file>`.
    public static func relativePath(file: String, language: TourLanguage) -> String {
        "Audio/\(language.rawValue)/\(file)"
    }
}
