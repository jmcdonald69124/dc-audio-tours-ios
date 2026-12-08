import Foundation
import Testing
@testable import TourKit

private func stop(_ id: String, _ order: Int, keys: [String]? = nil, subs: [String] = []) -> Stop {
    Stop(id: id, order: order, contentKey: "t/\(id)", station: "S", name: LocalizedText(["en": id]), audioKeys: keys,
         subStops: subs.map { SubStopRef(id: $0, name: LocalizedText(["en": $0])) })
}

private let freeTour = Tour(id: "free", isFree: true, title: LocalizedText(["en": "Free"]),
                            stops: [stop("f0", 0), stop("f1", 1, subs: ["room"])])
private let paidTour = Tour(id: "paid", title: LocalizedText(["en": "Paid"]),
                           stops: [stop("p0", 0, keys: ["paid-p0", "p0"], subs: ["a", "b"]), stop("p1", 1), stop("p2", 2, subs: ["c"])])
// An area tour that reuses p1 from the paid tour.
private let areaTour = Tour(id: "area", kind: .area, title: LocalizedText(["en": "Area"]),
                            stops: [stop("a0", 0), stop("p1", 1)])
private let catalog = Catalog(freeTourId: "free", tours: [freeTour, paidTour, areaTour])
private let policy = AccessPolicy(catalog: catalog)

@Suite("Offline planner")
struct OfflinePlannerTests {
    @Test func freeTourPlansEveryStopAndSubStop() {
        let plan = OfflinePlanner.plan(tour: freeTour, language: .en, policy: policy, entitlements: .none)
        #expect(plan.lockedStopIds.isEmpty && !plan.isPartial)
        #expect(plan.items.map(\.primaryFile) == [
            "f0-en.mp3", "f1-en.mp3", "f1-sub-room-directions-en.mp3", "f1-sub-room-en.mp3",
        ])
    }

    @Test func unownedPaidTourPlansOnlyTheFreeFirstStop() {
        let plan = OfflinePlanner.plan(tour: paidTour, language: .es, policy: policy, entitlements: .none)
        #expect(plan.isPartial)
        #expect(plan.lockedStopIds == ["p1", "p2"])
        // First stop's narration and its sub-stops are allowed; nothing from p1/p2.
        #expect(plan.items.allSatisfy { $0.stopId == "p0" })
        #expect(plan.items.first?.candidates == ["paid-p0-es.mp3", "p0-es.mp3"])
        #expect(plan.items.count == 5)
    }

    @Test func ownedTourPlansEverything() {
        let plan = OfflinePlanner.plan(tour: paidTour, language: .en, policy: policy, entitlements: Entitlements(tourIds: ["paid"]))
        #expect(!plan.isPartial)
        #expect(Set(plan.items.map(\.stopId)) == ["p0", "p1", "p2"])
        #expect(plan.items.filter { $0.kind == .stop }.count == 3)
    }

    @Test func allAccessUnlocksEverything() {
        let plan = OfflinePlanner.plan(tour: paidTour, language: .ja, policy: policy, entitlements: Entitlements(allAccess: true))
        #expect(!plan.isPartial)
        #expect(plan.items.allSatisfy { $0.candidates.allSatisfy { $0.contains("-ja") && $0.hasSuffix(".mp3") } })
    }

    @Test func stopsSharedAcrossToursUnlockThroughOwnership() {
        // The area tour reuses p1, which is unlocked by owning "paid"; a0 is its free first stop.
        let plan = OfflinePlanner.plan(tour: areaTour, language: .en, policy: policy, entitlements: Entitlements(tourIds: ["paid"]))
        #expect(!plan.isPartial)
        #expect(plan.items.map(\.stopId) == ["a0", "p1"])
        let locked = OfflinePlanner.plan(tour: areaTour, language: .en, policy: policy, entitlements: .none)
        #expect(locked.lockedStopIds == ["p1"])
    }

    @Test func subStopClipsFollowTheTextWhenContentIsGiven() {
        func sub(_ id: String, narration: String, directions: String) -> SubStopContent {
            SubStopContent(id: id, name: id, directions: directions, narration: narration, tips: "")
        }
        let content = LanguageContent(stops: [
            "t/p0": StopContent(narration: String(repeating: "x", count: 1500), tips: "", notice: nil, subStops: [
                sub("a", narration: "hello", directions: ""),            // narration only
                sub("b", narration: "", directions: "turn left"),        // directions only
            ]),
        ])
        let plan = OfflinePlanner.plan(tour: paidTour, language: .en, policy: policy, entitlements: .none, content: content)
        #expect(plan.items.map(\.primaryFile) == ["paid-p0-en.mp3", "p0-sub-a-en.mp3", "p0-sub-b-directions-en.mp3"])
        // 1500 characters at 15 chars/s = 100 s of audio.
        #expect(plan.items[0].estimatedBytes == Int64(100 * SizeEstimator.bytesPerSecond))
    }

    @Test func estimatesFallBackToTheAverageWithoutText() {
        let plan = OfflinePlanner.plan(tour: freeTour, language: .en, policy: policy, entitlements: .none)
        #expect(plan.estimatedBytes == Int64(plan.items.count) * SizeEstimator.fallbackBytes)
        #expect(SizeEstimator.bytes(characters: 0, language: .zh) == SizeEstimator.fallbackBytes)
        // CJK is read slower per character, so the same text length yields a bigger file.
        #expect(SizeEstimator.bytes(characters: 600, language: .zh) > SizeEstimator.bytes(characters: 600, language: .en))
    }

    @Test func resumeSkipsFilesThatAreAlreadyComplete() {
        let plan = OfflinePlanner.plan(tour: paidTour, language: .en, policy: policy, entitlements: Entitlements(tourIds: ["paid"]))
        let done: Set<String> = ["p0-en.mp3", "p1-en.mp3"]   // p0 completed via its *fallback* candidate
        let remaining = plan.remaining { done.contains($0) }
        #expect(!remaining.contains { $0.stopId == "p1" && $0.kind == .stop })
        #expect(!remaining.contains { $0.stopId == "p0" && $0.kind == .stop })
        #expect(remaining.count == plan.items.count - 2)
        #expect(plan.remainingBytes { done.contains($0) } < plan.estimatedBytes)
        #expect(plan.fractionComplete { _ in true } == 1)
        #expect(plan.fractionComplete { _ in false } == 0)
    }
}

@Suite("Offline policy")
struct OfflinePolicyTests {
    @Test func httpStatusesMapToActions() {
        #expect(OfflinePolicy.action(forStatus: 200, hasMoreCandidates: false) == .accept)
        #expect(OfflinePolicy.action(forStatus: 206, hasMoreCandidates: false) == .accept)
        #expect(OfflinePolicy.action(forStatus: 403, hasMoreCandidates: true) == .tryNextCandidate)
        #expect(OfflinePolicy.action(forStatus: 403, hasMoreCandidates: false) == .needsPurchase)
        #expect(OfflinePolicy.action(forStatus: 401, hasMoreCandidates: false) == .needsPurchase)
        #expect(OfflinePolicy.action(forStatus: 404, hasMoreCandidates: true) == .tryNextCandidate)
        #expect(OfflinePolicy.action(forStatus: 404, hasMoreCandidates: false) == .missingOnServer)
        #expect(OfflinePolicy.action(forStatus: 503, hasMoreCandidates: false) == .retry)
        #expect(OfflinePolicy.action(forStatus: 429, hasMoreCandidates: false) == .retry)
        #expect(OfflinePolicy.action(forStatus: 418, hasMoreCandidates: false) == .fail)
    }

    @Test func backoffDoublesAndIsCapped() {
        #expect(OfflinePolicy.retryDelay(attempt: 1) == 2)
        #expect(OfflinePolicy.retryDelay(attempt: 2) == 4)
        #expect(OfflinePolicy.retryDelay(attempt: 4) == 16)
        #expect(OfflinePolicy.retryDelay(attempt: 50) == 120)
        #expect(OfflinePolicy.retryDelay(attempt: 0) == 2)
    }

    @Test func integrityNeedsNonZeroAndMatchingLength() {
        #expect(!OfflinePolicy.isIntact(actualBytes: 0, expectedBytes: nil))
        #expect(OfflinePolicy.isIntact(actualBytes: 10, expectedBytes: nil))
        #expect(OfflinePolicy.isIntact(actualBytes: 10, expectedBytes: -1))      // unknown length
        #expect(OfflinePolicy.isIntact(actualBytes: 10, expectedBytes: 10))
        #expect(!OfflinePolicy.isIntact(actualBytes: 9, expectedBytes: 10))
    }

    @Test func freeSpaceCheckKeepsAMargin() {
        #expect(OfflinePolicy.requiredFreeSpace(forEstimatedBytes: 70_000_000) == 130_000_000)
        #expect(OfflinePolicy.hasEnoughSpace(available: 129_000_000, estimatedBytes: 70_000_000) == false)
        #expect(OfflinePolicy.hasEnoughSpace(available: 131_000_000, estimatedBytes: 70_000_000))
        #expect(OfflinePolicy.hasEnoughSpace(available: nil, estimatedBytes: 1_000_000_000))
    }

    @Test func localPathIsPerLanguage() {
        #expect(OfflinePolicy.relativePath(file: "x-en.mp3", language: .en) == "Audio/en/x-en.mp3")
    }
}

@Suite("Offline planner on real content")
struct OfflineRealContentTests {
    private static let dir: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("App/DCAudioTours/Resources/Content")
    }()

    @Test func everyTourPlansCleanlyInEveryLanguage() throws {
        let real = try Catalog.decode(from: Data(contentsOf: Self.dir.appendingPathComponent("catalog.json")))
        let realPolicy = AccessPolicy(catalog: real)
        for language in TourLanguage.allCases {
            let content = try LanguageContent.decode(from: Data(contentsOf: Self.dir.appendingPathComponent("content/\(language.rawValue).json")))
            for tour in real.tours {
                let owned = OfflinePlanner.plan(tour: tour, language: language, policy: realPolicy,
                                                entitlements: Entitlements(allAccess: true), content: content)
                #expect(!owned.isPartial)
                #expect(Set(owned.items.map(\.primaryFile)).count == owned.items.count, "duplicate file in \(tour.id)")
                #expect(owned.items.allSatisfy { !$0.candidates.isEmpty && $0.candidates.allSatisfy { $0.hasSuffix("-\(language.rawValue).mp3") } })
                #expect(owned.items.filter { $0.kind == .stop }.count == tour.stops.count, "missing stop narration in \(tour.id)")

                let preview = OfflinePlanner.plan(tour: tour, language: language, policy: realPolicy, entitlements: .none, content: content)
                #expect(preview.items.contains { $0.stopId == tour.stops[0].id })
                #expect(preview.items.count <= owned.items.count)
            }
        }
    }
}
