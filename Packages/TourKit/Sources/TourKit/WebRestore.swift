import Foundation

/// Pure helpers for "Restore from website purchase": a listener proves their email with a 6-digit code
/// and the tours they bought on dcaudiotours.com unlock in the app.

// MARK: - Email

public enum EmailValidator {
    /// A pragmatic check, not RFC 5322: one `@`, a non-empty local part, a dotted domain, no spaces.
    /// The server has the final say (it answers 400 for an address it rejects).
    public static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isValid(_ raw: String) -> Bool {
        let email = normalized(raw)
        guard email.count <= 254, !email.contains(where: { $0.isWhitespace }) else { return false }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = parts[0], domain = parts[1]
        guard !local.isEmpty, local.count <= 64 else { return false }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
        }
        // Top-level label: at least 2 characters.
        return (labels.last?.count ?? 0) >= 2
    }
}

// MARK: - Code input

public enum RestoreCode {
    public static let length = 6

    /// Keeps ASCII digits only (also converts nothing else: pasted "123 456" becomes "123456") and caps the length.
    public static func sanitize(_ raw: String) -> String {
        String(raw.filter { $0 >= "0" && $0 <= "9" }.prefix(length))
    }

    public static func isComplete(_ raw: String) -> Bool {
        sanitize(raw).count == length && sanitize(raw) == raw
    }
}

// MARK: - Resend cooldown

public struct ResendCooldown: Equatable, Sendable {
    public static let defaultSeconds: TimeInterval = 30

    public let seconds: TimeInterval
    public private(set) var lastSent: Date?

    public init(seconds: TimeInterval = ResendCooldown.defaultSeconds, lastSent: Date? = nil) {
        self.seconds = seconds; self.lastSent = lastSent
    }

    public mutating func markSent(at date: Date = Date()) { lastSent = date }
    public mutating func reset() { lastSent = nil }

    /// Whole seconds still to wait (rounded up), 0 when a new code may be requested.
    public func remaining(at now: Date = Date()) -> Int {
        guard let lastSent else { return 0 }
        let left = seconds - now.timeIntervalSince(lastSent)
        // A clock that moved backwards must not lock the button for longer than the cooldown.
        return left <= 0 ? 0 : Int(min(left, seconds).rounded(.up))
    }

    public func canResend(at now: Date = Date()) -> Bool { remaining(at: now) == 0 }
}

// MARK: - Merging entitlements

extension Entitlements {
    /// StoreKit-owned UNION web-owned. Neither source can remove what the other grants.
    public func merged(with other: Entitlements) -> Entitlements {
        Entitlements(tourIds: tourIds.union(other.tourIds), allAccess: allAccess || other.allAccess)
    }

    /// Entitlements for tours bought on the website; ids that are not in the catalog are dropped.
    public static func web(tourIds: some Sequence<String>, knownTourIds: Set<String>) -> Entitlements {
        Entitlements(tourIds: Set(tourIds).intersection(knownTourIds))
    }
}

/// What the listener owns, for the Settings footer.
public enum OwnedSummary: Equatable, Sendable {
    case nothing
    case some(Int)
    case everything

    /// `paidTourIds`: every tour that costs money. Owning all of them (or the all-access pass) is "everything".
    public init(_ entitlements: Entitlements, paidTourIds: Set<String>) {
        if entitlements.allAccess { self = .everything; return }
        let owned = entitlements.tourIds.intersection(paidTourIds)
        if owned.isEmpty { self = .nothing }
        else if !paidTourIds.isEmpty && owned.count == paidTourIds.count { self = .everything }
        else { self = .some(owned.count) }
    }
}
