import Foundation
import Observation
import TourKit
import UIKit

// MARK: - Public model types

/// A tour saved (or being saved) for one language. Persisted as JSON in Application Support/Audio/manifest.json.
struct OfflinePackRecord: Codable, Equatable, Identifiable {
    var tourId: String
    var language: TourLanguage
    /// Plan item id → file name actually stored (the item's first candidate that the server had).
    var files: [String: String] = [:]
    /// Items the server has no clip for (404 on every candidate); they never block completion.
    var skipped: [String] = []
    var itemCount: Int
    /// Bytes on disk for this pack's files.
    var bytes: Int64 = 0
    var complete = false
    /// The server answered 401/403: the audio token is missing/expired or doesn't cover the tour.
    var needsRefresh = false
    /// The listener cancelled; kept files stay, but nothing resumes automatically.
    var paused = false
    var updatedAt = Date()

    var id: String { OfflineStore.key(tourId: tourId, language: language) }
}

enum OfflineFailure: Equatable {
    case notEnoughSpace
    case needsPurchase
    case interrupted
}

enum OfflinePackState: Equatable {
    case notDownloaded
    case downloading(progress: Double)
    case downloaded(bytes: Int64)
    /// 403 from the audio gate: the listener must purchase or refresh; never retried automatically.
    case needsPurchase
    case failed(OfflineFailure)
}

enum OfflineStoreError: Error { case integrity }

// MARK: - File helpers (nonisolated: used by the session delegate off the main thread)

enum OfflineFiles {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Audio", isDirectory: true)
    }

    static func directory(for language: TourLanguage) -> URL {
        root.appendingPathComponent(language.rawValue, isDirectory: true)
    }

    static func fileURL(_ file: String, language: TourLanguage) -> URL {
        directory(for: language).appendingPathComponent(file)
    }

    static var manifestURL: URL { root.appendingPathComponent("manifest.json") }

    /// Creates Audio/<lang>/ and keeps it out of iCloud / iTunes backups (the audio can always be re-downloaded).
    @discardableResult
    static func ensureDirectory(for language: TourLanguage) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        excludeFromBackup(root)
        let dir = directory(for: language)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        excludeFromBackup(dir)
        return dir
    }

    static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    static func size(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    static func isCompleteFile(_ url: URL) -> Bool { size(of: url) > 0 }

    /// Verifies the downloaded temp file and moves it into place. The file only ever appears under its final name
    /// after the integrity check, so "the file exists" means "the file is complete".
    static func store(downloaded location: URL, file: String, language: TourLanguage, expectedBytes: Int64?) throws -> Int64 {
        let fm = FileManager.default
        let dir = try ensureDirectory(for: language)
        let destination = dir.appendingPathComponent(file)
        let staging = dir.appendingPathComponent(file + ".part")
        if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
        try fm.moveItem(at: location, to: staging)
        let bytes = size(of: staging)
        guard OfflinePolicy.isIntact(actualBytes: bytes, expectedBytes: expectedBytes) else {
            try? fm.removeItem(at: staging)
            throw OfflineStoreError.integrity
        }
        excludeFromBackup(staging)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
        return bytes
    }

    /// Free space the system would give this app, including space it can reclaim from caches.
    static func availableBytes() -> Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    static func removeStagingFiles() {
        let fm = FileManager.default
        for language in TourLanguage.allCases {
            let names = (try? fm.contentsOfDirectory(atPath: directory(for: language).path)) ?? []
            for name in names where name.hasSuffix(".part") {
                try? fm.removeItem(at: directory(for: language).appendingPathComponent(name))
            }
        }
    }
}

// MARK: - Background session plumbing

/// Stored in `URLSessionTask.taskDescription` so a task that finishes while the app is not running can still be
/// filed correctly when the system relaunches the app and reconnects the session.
struct OfflineTaskInfo: Codable {
    var key: String
    var tourId: String
    var language: TourLanguage
    var itemId: String
    var candidates: [String]
    var candidate: Int

    var file: String { candidates[candidate] }
    var hasMoreCandidates: Bool { candidate + 1 < candidates.count }

    init(key: String, tourId: String, language: TourLanguage, itemId: String, candidates: [String], candidate: Int) {
        self.key = key; self.tourId = tourId; self.language = language
        self.itemId = itemId; self.candidates = candidates; self.candidate = candidate
    }

    init?(task: URLSessionTask) {
        guard let text = task.taskDescription, let data = text.data(using: .utf8),
              let info = try? JSONDecoder().decode(OfflineTaskInfo.self, from: data),
              info.candidates.indices.contains(info.candidate) else { return nil }
        self = info
    }

    var encoded: String? {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}

enum OfflineTaskResult {
    case stored(bytes: Int64)
    case http(status: Int)
    case integrity
    case ioError
    case failed(resumeData: Data?)
    case cancelled
}

/// Runs on the session's delegate queue. It does the only time-critical work (moving the temp file before the
/// system deletes it) and forwards everything else to the main actor.
final class OfflineSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var onProgress: (@Sendable (OfflineTaskInfo, Int, Double) -> Void)?
    var onResult: (@Sendable (OfflineTaskInfo, Int, OfflineTaskResult) -> Void)?
    var onFinishedEvents: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var reported = Set<Int>()
    private var lastFraction = [Int: Double]()

    private func markReported(_ id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return reported.insert(id).inserted
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0, let info = OfflineTaskInfo(task: downloadTask) else { return }
        let fraction = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        lock.lock()
        let previous = lastFraction[downloadTask.taskIdentifier] ?? -1
        let send = fraction - previous >= 0.02
        if send { lastFraction[downloadTask.taskIdentifier] = fraction }
        lock.unlock()
        if send { onProgress?(info, downloadTask.taskIdentifier, fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let info = OfflineTaskInfo(task: downloadTask) else { return }
        guard markReported(downloadTask.taskIdentifier) else { return }
        let http = downloadTask.response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 || status == 206 else {
            // Error bodies are delivered as "downloaded files" too; classify by status instead.
            onResult?(info, downloadTask.taskIdentifier, .http(status: status))
            return
        }
        // A resumed (206) download reports only the remaining length, so only a plain 200 is length-checked.
        let announced = http?.expectedContentLength ?? -1
        let expected: Int64? = (status == 200 && announced > 0) ? announced : nil
        do {
            let bytes = try OfflineFiles.store(downloaded: location, file: info.file, language: info.language, expectedBytes: expected)
            onResult?(info, downloadTask.taskIdentifier, .stored(bytes: bytes))
        } catch OfflineStoreError.integrity {
            onResult?(info, downloadTask.taskIdentifier, .integrity)
        } catch {
            onResult?(info, downloadTask.taskIdentifier, .ioError)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let info = OfflineTaskInfo(task: task) else { return }
        lock.lock(); lastFraction[task.taskIdentifier] = nil; lock.unlock()
        guard let error else {
            // Success was already reported from didFinishDownloadingTo.
            lock.lock(); reported.remove(task.taskIdentifier); lock.unlock()
            return
        }
        guard markReported(task.taskIdentifier) else {
            lock.lock(); reported.remove(task.taskIdentifier); lock.unlock()
            return
        }
        lock.lock(); reported.remove(task.taskIdentifier); lock.unlock()
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled {
            onResult?(info, task.taskIdentifier, .cancelled)
        } else {
            onResult?(info, task.taskIdentifier, .failed(resumeData: ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onFinishedEvents?()
    }
}

/// SwiftUI has no hook for `handleEventsForBackgroundURLSession`; this adaptor provides it. When the system relaunches
/// the app because downloads finished, touching `AppModel.shared` recreates the session with the same identifier,
/// which delivers the pending delegate callbacks.
@MainActor
final class OfflineAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == OfflineStore.sessionIdentifier else { completionHandler(); return }
        OfflineStore.backgroundCompletionHandler = completionHandler
        _ = AppModel.shared.offline
    }
}

// MARK: - Store

/// Offline tour packs: downloads a tour's audio for one language with a background `URLSession`, stores it under
/// Application Support/Audio/<lang>/ and tells the player where the local files are.
///
/// What to download is decided by TourKit (`OfflinePlanner`); this class does the I/O.
/// Failure handling: transient errors retry with exponential backoff (max 5 attempts per clip); a 401/403 marks the
/// pack "needs purchase/refresh" and is never retried automatically; a 404 on every candidate skips that clip.
@MainActor @Observable
final class OfflineStore {
    nonisolated static let sessionIdentifier = "com.fettink.dcaudiotours.offline"
    static var backgroundCompletionHandler: (() -> Void)?

    nonisolated static func key(tourId: String, language: TourLanguage) -> String { "\(language.rawValue)/\(tourId)" }

    // MARK: Observable state

    private(set) var packs: [String: OfflinePackRecord] = [:]
    /// 0...1 per pack currently downloading.
    private(set) var progress: [String: Double] = [:]
    private(set) var failures: [String: OfflineFailure] = [:]
    /// "<lang>/<file>" for every complete clip on disk (cheap, observable "is it offline?" lookups for badges).
    private(set) var localFiles: Set<String> = []
    private(set) var allowsCellular: Bool

    // MARK: Hooks wired by AppModel

    /// HOOK: the audio entitlement token, appended as `?t=` to every request. Set by AppModel.
    @ObservationIgnored var tokenProvider: () -> String? = { nil }
    /// Builds the plan for a pack (needs catalog, policy and entitlements, which this class does not own).
    @ObservationIgnored var planProvider: ((String, TourLanguage) -> AudioDownloadPlan?)?

    // MARK: Private state

    private struct Active {
        var plan: AudioDownloadPlan
        var pending: Set<String>          // plan item ids not yet stored / skipped
        var attempts: [String: Int] = [:]
    }

    @ObservationIgnored private var active: [String: Active] = [:]
    /// taskIdentifier → (pack key, fraction) for tasks that are running.
    @ObservationIgnored private var inflight: [Int: (key: String, fraction: Double)] = [:]
    private let baseURL: URL
    private let delegate = OfflineSessionDelegate()
    @ObservationIgnored private var session: URLSession!

    private enum Keys { static let cellular = "offline.allowsCellular" }

    init(baseURL: URL) {
        self.baseURL = baseURL
        allowsCellular = UserDefaults.standard.bool(forKey: Keys.cellular)   // default: Wi-Fi only

        delegate.onProgress = { [weak self] info, taskId, fraction in
            Task { @MainActor in self?.handleProgress(info, taskId: taskId, fraction: fraction) }
        }
        delegate.onResult = { [weak self] info, taskId, result in
            Task { @MainActor in self?.handleResult(info, taskId: taskId, result) }
        }
        delegate.onFinishedEvents = {
            Task { @MainActor in
                OfflineStore.backgroundCompletionHandler?()
                OfflineStore.backgroundCompletionHandler = nil
            }
        }

        loadManifest()
        OfflineFiles.removeStagingFiles()
        scanLocalFiles()

        // Same identifier on every launch: the system hands back tasks that kept running or finished while we were gone.
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    // MARK: Queries

    func state(tourId: String, language: TourLanguage) -> OfflinePackState {
        let key = Self.key(tourId: tourId, language: language)
        if active[key] != nil { return .downloading(progress: progress[key] ?? 0) }
        if let record = packs[key] {
            if record.needsRefresh { return .needsPurchase }
            if record.complete { return .downloaded(bytes: record.bytes) }
        }
        if let failure = failures[key] { return failure == .needsPurchase ? .needsPurchase : .failed(failure) }
        return .notDownloaded
    }

    /// Records with something on disk, largest first.
    var records: [OfflinePackRecord] {
        packs.values.filter { $0.bytes > 0 || $0.complete }.sorted { $0.bytes > $1.bytes }
    }

    var totalBytes: Int64 { packs.values.reduce(0) { $0 + $1.bytes } }

    /// True if the clip (any of its candidate files) is on disk.
    func hasLocal(files: [String], language: TourLanguage) -> Bool {
        files.contains { localFiles.contains("\(language.rawValue)/\($0)") }
    }

    /// Local file URLs for the candidate files that exist, in preference order. Put these *before* the streaming
    /// URLs: if a local file turns out to be unreadable, the player falls through to streaming.
    func localURLs(forFiles files: [String], language: TourLanguage) -> [URL] {
        files.compactMap { file in
            guard localFiles.contains("\(language.rawValue)/\(file)") else { return nil }
            let url = OfflineFiles.fileURL(file, language: language)
            return OfflineFiles.isCompleteFile(url) ? url : nil
        }
    }

    // MARK: Settings

    func setAllowsCellular(_ allowed: Bool) {
        guard allowed != allowsCellular else { return }
        allowsCellular = allowed
        UserDefaults.standard.set(allowed, forKey: Keys.cellular)
        // Requests carry the setting they were created with, so restart what is running under the new rule.
        Task { await restartActiveDownloads() }
    }

    // MARK: Start / cancel / remove

    /// Starts (or resumes) a pack. Already complete clips are kept; only the rest is fetched.
    func download(plan: AudioDownloadPlan) {
        start(plan: plan, inflightItems: [], checkSpace: true)
    }

    func cancel(tourId: String, language: TourLanguage) {
        let key = Self.key(tourId: tourId, language: language)
        active[key] = nil
        progress[key] = nil
        if var record = packs[key] { record.paused = true; packs[key] = record; saveManifest() }
        Task { await cancelTasks(forKey: key) }
        inflight = inflight.filter { $0.value.key != key }
    }

    /// Deletes a pack's audio, except clips another downloaded tour of the same language still needs.
    func remove(tourId: String, language: TourLanguage) {
        let key = Self.key(tourId: tourId, language: language)
        active[key] = nil
        progress[key] = nil
        failures[key] = nil
        Task { await cancelTasks(forKey: key) }
        inflight = inflight.filter { $0.value.key != key }
        guard let record = packs.removeValue(forKey: key) else { return }
        let stillNeeded = Set(packs.values.filter { $0.language == language }.flatMap { $0.files.values })
        for file in record.files.values where !stillNeeded.contains(file) {
            try? FileManager.default.removeItem(at: OfflineFiles.fileURL(file, language: language))
        }
        saveManifest()
        scanLocalFiles()
    }

    func removeAll() {
        active.removeAll(); progress.removeAll(); failures.removeAll(); inflight.removeAll()
        Task { await cancelTasks(forKey: nil) }
        packs.removeAll()
        try? FileManager.default.removeItem(at: OfflineFiles.root)
        for language in TourLanguage.allCases { _ = try? OfflineFiles.ensureDirectory(for: language) }
        saveManifest()
        scanLocalFiles()
    }

    /// Call at launch and when the app returns to the foreground: reconnects to tasks the system kept running and
    /// restarts anything unfinished that has no task (e.g. a backoff timer died with the process).
    func reconcile() async {
        let tasks = await allTasks()
        var running = Set<String>()
        for task in tasks where task.state == .running || task.state == .suspended {
            guard let info = OfflineTaskInfo(task: task) else { continue }
            running.insert("\(info.key)|\(info.itemId)")
            let expected = task.countOfBytesExpectedToReceive
            let fraction = expected > 0 ? min(1, Double(task.countOfBytesReceived) / Double(expected)) : 0
            inflight[task.taskIdentifier] = (info.key, fraction)
        }
        for record in packs.values where !record.complete && !record.paused && !record.needsRefresh {
            let key = record.id
            guard active[key] == nil, let plan = planProvider?(record.tourId, record.language) else { continue }
            let items = Set(plan.items.map(\.id)).filter { running.contains("\(key)|\($0)") }
            start(plan: plan, inflightItems: items, checkSpace: false)
        }
    }

    // MARK: Core

    private func start(plan: AudioDownloadPlan, inflightItems: Set<String>, checkSpace: Bool) {
        let key = Self.key(tourId: plan.tourId, language: plan.language)
        guard active[key] == nil else { return }
        if plan.isPartial { failures[key] = .needsPurchase; return }
        failures[key] = nil

        let language = plan.language
        let remaining = plan.remaining { self.localFiles.contains("\(language.rawValue)/\($0)") }
        var record = packs[key] ?? OfflinePackRecord(tourId: plan.tourId, language: language, itemCount: plan.items.count)
        record.itemCount = plan.items.count
        record.paused = false
        record.needsRefresh = false
        packs[key] = record

        if remaining.isEmpty {
            adopt(plan: plan)
            return
        }
        if checkSpace {
            let needed = remaining.filter { !inflightItems.contains($0.id) }.reduce(Int64(0)) { $0 + $1.estimatedBytes }
            if !OfflinePolicy.hasEnoughSpace(available: OfflineFiles.availableBytes(), estimatedBytes: needed) {
                failures[key] = .notEnoughSpace
                if packs[key]?.bytes == 0 { packs[key] = nil }
                return
            }
        }
        do { try OfflineFiles.ensureDirectory(for: language) } catch { failures[key] = .interrupted; return }

        active[key] = Active(plan: plan, pending: Set(remaining.map(\.id)))
        progress[key] = progressValue(key: key)
        saveManifest()
        for item in remaining where !inflightItems.contains(item.id) {
            enqueue(item: item, candidate: 0, plan: plan)
        }
    }

    /// Everything the plan needs is already on disk (e.g. shared with another tour): record it as complete.
    private func adopt(plan: AudioDownloadPlan) {
        let key = Self.key(tourId: plan.tourId, language: plan.language)
        var record = packs[key] ?? OfflinePackRecord(tourId: plan.tourId, language: plan.language, itemCount: plan.items.count)
        for item in plan.items {
            if let file = item.candidates.first(where: { localFiles.contains("\(plan.language.rawValue)/\($0)") }) {
                record.files[item.id] = file
            }
        }
        refreshBytes(&record)
        record.complete = true
        record.updatedAt = Date()
        packs[key] = record
        saveManifest()
    }

    private func enqueue(item: AudioDownloadItem, candidate: Int, plan: AudioDownloadPlan) {
        guard item.candidates.indices.contains(candidate) else { return }
        let key = Self.key(tourId: plan.tourId, language: plan.language)
        let info = OfflineTaskInfo(key: key, tourId: plan.tourId, language: plan.language, itemId: item.id,
                                   candidates: item.candidates, candidate: candidate)
        // The audio gate wants the entitlement token on every request, free stops included.
        let url = AudioFiles.url(base: baseURL, file: info.file, token: tokenProvider())
        var request = URLRequest(url: url)
        request.allowsCellularAccess = allowsCellular
        let task = session.downloadTask(with: request)
        task.taskDescription = info.encoded
        inflight[task.taskIdentifier] = (key, 0)
        task.resume()
    }

    private func resumeTask(data: Data, info: OfflineTaskInfo) {
        let task = session.downloadTask(withResumeData: data)
        task.taskDescription = info.encoded
        inflight[task.taskIdentifier] = (info.key, 0)
        task.resume()
    }

    // MARK: Delegate events

    private func handleProgress(_ info: OfflineTaskInfo, taskId: Int, fraction: Double) {
        guard let dl = active[info.key], dl.pending.contains(info.itemId) else { return }
        inflight[taskId] = (info.key, fraction)
        progress[info.key] = progressValue(key: info.key)
    }

    private func handleResult(_ info: OfflineTaskInfo, taskId: Int, _ result: OfflineTaskResult) {
        let key = info.key
        // The finished task's share of progress is now accounted for by `pending`.
        inflight[taskId] = nil

        switch result {
        case .stored(let bytes):
            localFiles.insert("\(info.language.rawValue)/\(info.file)")
            var record = packs[key] ?? OfflinePackRecord(tourId: info.tourId, language: info.language, itemCount: 0)
            record.files[info.itemId] = info.file
            record.bytes += bytes
            record.updatedAt = Date()
            packs[key] = record
            complete(itemId: info.itemId, key: key)

        case .http(let status):
            switch OfflinePolicy.action(forStatus: status, hasMoreCandidates: info.hasMoreCandidates) {
            case .tryNextCandidate:
                enqueueNext(info)
            case .needsPurchase:
                markNeedsRefresh(key: key)
            case .missingOnServer:
                if var record = packs[key] { record.skipped.append(info.itemId); packs[key] = record }
                complete(itemId: info.itemId, key: key)
            case .retry, .accept:
                retry(info, resumeData: nil)
            case .fail:
                fail(key: key, reason: .interrupted)
            }

        case .integrity, .ioError:
            retry(info, resumeData: nil)

        case .failed(let resumeData):
            retry(info, resumeData: resumeData)

        case .cancelled:
            break
        }
    }

    private func enqueueNext(_ info: OfflineTaskInfo) {
        guard let dl = active[info.key], let item = dl.plan.items.first(where: { $0.id == info.itemId }) else { return }
        enqueue(item: item, candidate: info.candidate + 1, plan: dl.plan)
    }

    private func complete(itemId: String, key: String) {
        guard var dl = active[key] else { saveManifest(); return }
        dl.pending.remove(itemId)
        active[key] = dl
        if dl.pending.isEmpty {
            active[key] = nil
            progress[key] = nil
            failures[key] = nil
            inflight = inflight.filter { $0.value.key != key }
            if var record = packs[key] {
                refreshBytes(&record)
                record.complete = true
                record.updatedAt = Date()
                packs[key] = record
            }
            Haptics.arrival()
        } else {
            progress[key] = progressValue(key: key)
        }
        saveManifest()
    }

    /// Retries with exponential backoff, then gives up and marks the pack interrupted.
    private func retry(_ info: OfflineTaskInfo, resumeData: Data?) {
        let key = info.key
        guard var dl = active[key], dl.pending.contains(info.itemId) else { return }
        let attempt = (dl.attempts[info.itemId] ?? 0) + 1
        dl.attempts[info.itemId] = attempt
        active[key] = dl
        guard attempt <= OfflinePolicy.maxAttempts else { fail(key: key, reason: .interrupted); return }
        let delay = OfflinePolicy.retryDelay(attempt: attempt)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, let current = self.active[key], current.pending.contains(info.itemId),
                  let item = current.plan.items.first(where: { $0.id == info.itemId }) else { return }
            if let resumeData { self.resumeTask(data: resumeData, info: info) }
            else { self.enqueue(item: item, candidate: info.candidate, plan: current.plan) }
        }
    }

    private func fail(key: String, reason: OfflineFailure) {
        active[key] = nil
        progress[key] = nil
        failures[key] = reason
        inflight = inflight.filter { $0.value.key != key }
        Task { await cancelTasks(forKey: key) }
        saveManifest()
    }

    /// 401/403: stop immediately. The listener has to purchase or refresh; retrying would just repeat the refusal.
    private func markNeedsRefresh(key: String) {
        active[key] = nil
        progress[key] = nil
        failures[key] = .needsPurchase
        inflight = inflight.filter { $0.value.key != key }
        if var record = packs[key] { record.needsRefresh = true; packs[key] = record }
        Task { await cancelTasks(forKey: key) }
        saveManifest()
    }

    private func progressValue(key: String) -> Double {
        guard let dl = active[key], !dl.plan.items.isEmpty else { return 0 }
        let total = Double(dl.plan.items.count)
        let done = total - Double(dl.pending.count)
        let partial = inflight.values.filter { $0.key == key }.reduce(0.0) { $0 + $1.fraction }
        return min(1, (done + partial) / total)
    }

    private func refreshBytes(_ record: inout OfflinePackRecord) {
        record.bytes = Set(record.files.values).reduce(Int64(0)) {
            $0 + OfflineFiles.size(of: OfflineFiles.fileURL($1, language: record.language))
        }
    }

    // MARK: Session helpers

    private func allTasks() async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { continuation.resume(returning: $0) }
        }
    }

    private func cancelTasks(forKey key: String?) async {
        for task in await allTasks() {
            guard let info = OfflineTaskInfo(task: task) else { continue }
            if key == nil || info.key == key { task.cancel() }
        }
    }

    /// Cellular preference changed: cancel running tasks and enqueue them again under the new rule.
    private func restartActiveDownloads() async {
        let plans = active.values.map(\.plan)
        for plan in plans {
            let key = Self.key(tourId: plan.tourId, language: plan.language)
            active[key] = nil
            await cancelTasks(forKey: key)
            inflight = inflight.filter { $0.value.key != key }
            start(plan: plan, inflightItems: [], checkSpace: false)
        }
    }

    // MARK: Persistence

    private func loadManifest() {
        guard let data = try? Data(contentsOf: OfflineFiles.manifestURL),
              let decoded = try? JSONDecoder().decode([String: OfflinePackRecord].self, from: data) else { return }
        packs = decoded
    }

    private func saveManifest() {
        do {
            try OfflineFiles.ensureDirectory(for: .en)
            let data = try JSONEncoder().encode(packs)
            try data.write(to: OfflineFiles.manifestURL, options: .atomic)
        } catch {
            // The manifest can be rebuilt from re-planning; losing it costs bookkeeping, not audio.
        }
    }

    private func scanLocalFiles() {
        var found = Set<String>()
        for language in TourLanguage.allCases {
            let dir = OfflineFiles.directory(for: language)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names where name.hasSuffix(".mp3") && OfflineFiles.isCompleteFile(dir.appendingPathComponent(name)) {
                found.insert("\(language.rawValue)/\(name)")
            }
        }
        localFiles = found
    }
}
