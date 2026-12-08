import Foundation
import Testing
@testable import TourKit

private func freshDefaults() -> UserDefaults {
    let name = "LegalTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@Suite("Legal acceptance")
struct LegalAcceptanceTests {
    @Test func keyMirrorsTheWeb() {
        #expect(LegalAcceptance.currentVersion == "v2")
        #expect(LegalAcceptance.storageKey() == "tos_v2_accepted")
        #expect(LegalAcceptance.storageKey(version: "v1") == "tos_v1_accepted")
    }

    @Test func startsNotAcceptedThenRemembers() {
        let acceptance = LegalAcceptance(defaults: freshDefaults(), now: { Date(timeIntervalSince1970: 0) })
        #expect(!acceptance.isAccepted)
        #expect(acceptance.record == nil)

        let record = acceptance.accept()
        #expect(acceptance.isAccepted)
        #expect(record.version == "v2")
        #expect(record.acceptedAt.hasPrefix("1970-01-01T00:00:00"))
        #expect(acceptance.record == record)
    }

    @Test func storedAsTheWebsJsonRecord() throws {
        let defaults = freshDefaults()
        LegalAcceptance(defaults: defaults).accept()
        let raw = try #require(defaults.string(forKey: "tos_v2_accepted"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        #expect(object["accepted"] as? Bool == true)
        #expect(object["version"] as? String == "v2")
        #expect(object["acceptedAt"] is String)
    }

    @Test func legacyTrueMarkerCounts() {
        let defaults = freshDefaults()
        defaults.set("true", forKey: "tos_v2_accepted")
        let acceptance = LegalAcceptance(defaults: defaults)
        #expect(acceptance.isAccepted)
        #expect(acceptance.record?.acceptedAt == "")
    }

    @Test func garbageOrDeclinedRecordIsNotAcceptance() {
        let defaults = freshDefaults()
        defaults.set("not json", forKey: "tos_v2_accepted")
        #expect(!LegalAcceptance(defaults: defaults).isAccepted)
        defaults.set("{\"accepted\":false,\"acceptedAt\":\"\",\"version\":\"v2\"}", forKey: "tos_v2_accepted")
        #expect(!LegalAcceptance(defaults: defaults).isAccepted)
    }

    @Test func newVersionAsksAgain() {
        let defaults = freshDefaults()
        LegalAcceptance(defaults: defaults, version: "v1").accept()
        #expect(LegalAcceptance(defaults: defaults, version: "v1").isAccepted)
        #expect(!LegalAcceptance(defaults: defaults, version: "v2").isAccepted)
    }

    @Test func earlierV1AcceptanceIsVoidUnderV2() {
        let defaults = freshDefaults()
        defaults.set("true", forKey: "tos_v1_accepted")
        LegalAcceptance(defaults: defaults, version: "v1").accept()
        #expect(!LegalAcceptance(defaults: defaults).isAccepted)
    }

    @Test func resetForgets() {
        let acceptance = LegalAcceptance(defaults: freshDefaults())
        acceptance.accept()
        acceptance.reset()
        #expect(!acceptance.isAccepted)
    }
}

/// Decodes the real bundled legal.json, so a bad export fails here and not on someone's phone.
@Suite("Bundled legal text")
struct LegalContentTests {
    static let content: LegalContent = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }   // → repository root
        url.appendPathComponent("App/DCAudioTours/Resources/Content/legal.json")
        // swiftlint:disable:next force_try
        return try! LegalContent.decode(from: Data(contentsOf: url))
    }()

    @Test func versionMatchesAcceptanceKey() {
        #expect(Self.content.version == LegalAcceptance.currentVersion)
    }

    @Test func everyLanguageHasBothDocumentsComplete() throws {
        for language in TourLanguage.allCases {
            for kind in LegalKind.allCases {
                #expect(Self.content.languages[language.rawValue] != nil, "\(language) missing")
                let doc = try #require(Self.content.document(kind, language: language))
                #expect(!doc.title.isEmpty && !doc.updated.isEmpty, "\(language) \(kind) header")
                #expect(doc.sections.count >= 9, "\(language) \(kind) sections")
                for section in doc.sections {
                    #expect(!section.title.isEmpty && !section.body.isEmpty, "\(language) \(kind) \(section.id)")
                }
            }
            #expect(Self.content.document(.terms, language: language)?.agreeLabel?.isEmpty == false)
        }
    }

    @Test func termsHaveTheWebSectionsInOrderIncludingApple() throws {
        let terms = try #require(Self.content.document(.terms, language: .en))
        #expect(terms.sections.map(\.id) == ["what", "eligibility", "purchases", "license", "risk", "ai", "warranty",
                                             "liability", "thirdParty", "apple", "operator", "privacy", "changes", "contact"])
        let third = try #require(terms.sections.first { $0.id == "thirdParty" })
        #expect(third.body.contains("ElevenLabs") && third.body.contains("Google Firebase"))
    }

    @Test func privacyIsTheWebIntroPlusEightSubsections() throws {
        for language in TourLanguage.allCases {
            let privacy = try #require(Self.content.document(.privacy, language: language))
            #expect(privacy.sections.map(\.id) == ["intro", "collect", "location", "use", "share", "retention",
                                                   "rights", "transfer", "changes"], "\(language)")
        }
    }

    @Test func missingLanguageFallsBackToEnglish() {
        let en = Self.content.languages["en"]!
        let only = LegalContent(version: "v2", languages: ["en": en])
        #expect(only.document(.terms, language: .ja) == en.terms)
    }
}
