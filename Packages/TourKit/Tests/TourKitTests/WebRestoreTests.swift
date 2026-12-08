import Foundation
import Testing
@testable import TourKit

@Suite("Web restore helpers")
struct WebRestoreTests {
    @Test func validEmails() {
        for e in ["a@b.co", "first.last+tag@example.com", "  me@sub.example.org \n", "x@x-y.io"] {
            #expect(EmailValidator.isValid(e), "\(e)")
        }
    }

    @Test func invalidEmails() {
        for e in ["", "plain", "@example.com", "a@", "a@b", "a@b.", "a@.com", "a b@example.com",
                  "a@@example.com", "a@example..com", "a@-example.com", "a@example.c", "a@b@c.com"] {
            #expect(!EmailValidator.isValid(e), "\(e)")
        }
        #expect(!EmailValidator.isValid(String(repeating: "a", count: 70) + "@example.com"))
    }

    @Test func normalizedTrims() {
        #expect(EmailValidator.normalized("  me@example.com\n") == "me@example.com")
    }

    @Test func codeSanitising() {
        #expect(RestoreCode.sanitize("12a3-4 5") == "12345")
        #expect(RestoreCode.sanitize("123 456") == "123456")
        #expect(RestoreCode.sanitize("12345678") == "123456")
        #expect(RestoreCode.sanitize("abc") == "")
        #expect(RestoreCode.sanitize("") == "")
        #expect(RestoreCode.sanitize("٣١٢٤٥٦") == "") // non-ASCII digits are not accepted
        #expect(RestoreCode.isComplete("123456"))
        #expect(!RestoreCode.isComplete("12345"))
        #expect(!RestoreCode.isComplete("1234567"))
    }

    @Test func cooldown() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var c = ResendCooldown()
        #expect(c.canResend(at: t0))
        #expect(c.remaining(at: t0) == 0)
        c.markSent(at: t0)
        #expect(c.remaining(at: t0) == 30)
        #expect(c.remaining(at: t0.addingTimeInterval(0.2)) == 30)
        #expect(c.remaining(at: t0.addingTimeInterval(10)) == 20)
        #expect(!c.canResend(at: t0.addingTimeInterval(29.5)))
        #expect(c.canResend(at: t0.addingTimeInterval(30)))
        #expect(c.canResend(at: t0.addingTimeInterval(500)))
        // Clock moved backwards: never longer than the cooldown.
        #expect(c.remaining(at: t0.addingTimeInterval(-100)) == 30)
        c.reset()
        #expect(c.canResend(at: t0))
    }

    @Test func mergeIsAUnion() {
        let apple = Entitlements(tourIds: ["a", "b"])
        let web = Entitlements(tourIds: ["b", "c"])
        #expect(apple.merged(with: web) == Entitlements(tourIds: ["a", "b", "c"]))
        #expect(web.merged(with: apple) == apple.merged(with: web))
        #expect(apple.merged(with: Entitlements(allAccess: true)).allAccess)
        #expect(apple.merged(with: .none) == apple)
        #expect(Entitlements.none.merged(with: .none) == .none)
    }

    @Test func webEntitlementsIgnoreUnknownTours() {
        let e = Entitlements.web(tourIds: ["a", "ghost"], knownTourIds: ["a", "b"])
        #expect(e.tourIds == ["a"])
        #expect(!e.allAccess)
    }

    @Test func ownedSummary() {
        let paid: Set<String> = ["a", "b", "c"]
        #expect(OwnedSummary(.none, paidTourIds: paid) == .nothing)
        #expect(OwnedSummary(Entitlements(tourIds: ["a"]), paidTourIds: paid) == .some(1))
        #expect(OwnedSummary(Entitlements(tourIds: ["a", "ghost"]), paidTourIds: paid) == .some(1))
        #expect(OwnedSummary(Entitlements(tourIds: ["a", "b", "c"]), paidTourIds: paid) == .everything)
        #expect(OwnedSummary(Entitlements(allAccess: true), paidTourIds: paid) == .everything)
        #expect(OwnedSummary(.none, paidTourIds: []) == .nothing)
    }
}
