import Foundation
import Testing
@testable import TourKit

@Suite("Products")
struct ProductTests {
    private func tour(_ id: String, free: Bool = false) -> Tour {
        Tour(id: id, isFree: free, title: LocalizedText(["en": id]), stops: [])
    }

    private var catalog: Catalog {
        Catalog(freeTourId: "museums-monuments", tours: [
            tour("museums-monuments", free: true), tour("oddities"), tour("food-markets"),
            tour("music-lovers"), tour("area-national-mall"),
        ])
    }

    private let json = """
    {"bundleId":"com.fettink.dcaudiotours","products":[
      {"id":"com.fettink.dcaudiotours.all","kind":"all","tourIds":[],"usdCents":1999},
      {"id":"com.fettink.dcaudiotours.starter","kind":"bundle","tourIds":["oddities","food-markets"],"usdCents":699},
      {"id":"com.fettink.dcaudiotours.tour.music_lovers","kind":"tour","tourIds":["music-lovers"],"usdCents":399}
    ]}
    """

    @Test func decodesTheExportShape() throws {
        let products = try ProductCatalog.decode(from: Data(json.utf8))
        #expect(products.bundleId == "com.fettink.dcaudiotours")
        #expect(products.products.count == 3)
        #expect(products.allAccessProduct?.usdCents == 1999)
        #expect(products.tourIds(forProductId: "com.fettink.dcaudiotours.starter") == ["oddities", "food-markets"])
        #expect(products.tourProduct(forTourId: "music-lovers")?.id == "com.fettink.dcaudiotours.tour.music_lovers")
        #expect(products.bundleProducts(containing: "oddities").count == 1)
        #expect(products.tourIds(forProductId: "nope").isEmpty)
    }

    @Test func decodingDropsMalformedEntriesAndDuplicates() throws {
        let data = Data("""
        {"products":[{"id":"a","kind":"tour","tourIds":["x"],"usdCents":1},{"id":"b","kind":"weird"},{"kind":"tour"},
        {"id":"a","kind":"tour","tourIds":["y"],"usdCents":2}]}
        """.utf8)
        let products = try ProductCatalog.decode(from: data)
        #expect(products.bundleId == ProductCatalog.defaultBundleId)
        #expect(products.productIds == ["a"])
        #expect(products.products[0].tourIds == ["x"])
    }

    @Test func nonJSONThrows() {
        #expect(throws: (any Error).self) { try ProductCatalog.decode(from: Data("nope".utf8)) }
    }

    @Test func derivesProductIdsFromTheCatalog() {
        let derived = ProductCatalog.derived(from: catalog)
        #expect(derived.productIds.contains("com.fettink.dcaudiotours.all"))
        #expect(derived.productIds.contains("com.fettink.dcaudiotours.starter"))
        #expect(derived.productIds.contains("com.fettink.dcaudiotours.tour.area_national_mall"))
        #expect(derived.productIds.contains("com.fettink.dcaudiotours.tour.music_lovers"))
        #expect(!derived.productIds.contains("com.fettink.dcaudiotours.tour.museums_monuments"))
        #expect(derived.productIds.count == 2 + 4)
    }

    @Test func allAccessSetsTheFlag() {
        let e = ProductCatalog.derived(from: catalog).entitlements(owning: ["com.fettink.dcaudiotours.all"], catalog: catalog)
        #expect(e.allAccess)
    }

    @Test func bundleAndToursAccumulate() {
        let p = ProductCatalog.derived(from: catalog)
        let e = p.entitlements(
            owning: ["com.fettink.dcaudiotours.starter", "com.fettink.dcaudiotours.tour.music_lovers"], catalog: catalog)
        #expect(!e.allAccess)
        #expect(e.tourIds == ["oddities", "food-markets", "music-lovers"])
    }

    @Test func unknownIdsAndUnknownToursAreIgnored() {
        let p = ProductCatalog(products: [ProductEntry(id: "p", kind: .tour, tourIds: ["ghost"], usdCents: 399)])
        #expect(p.entitlements(owning: ["mystery", "p"], catalog: catalog) == .none)
        #expect(ProductCatalog.derived(from: catalog).entitlements(owning: [], catalog: catalog) == .none)
    }

    @Test func ownedStarterUnlocksItsStopsThroughAccessPolicy() {
        let e = ProductCatalog.derived(from: catalog).entitlements(owning: ["com.fettink.dcaudiotours.starter"], catalog: catalog)
        #expect(AccessPolicy(catalog: catalog).access(to: tour("oddities"), entitlements: e) == .owned)
    }
}

@Suite("Free preview stops")
struct FreePreviewTests {
    private func stop(_ id: String) -> Stop {
        try! JSONDecoder().decode(Stop.self, from: Data(#"{"id":"\#(id)","order":0,"contentKey":"t/\#(id)","station":"","lines":[],"name":{"en":"\#(id)"},"audioKeys":["\#(id)"],"subStops":[]}"#.utf8))
    }

    @Test func aTourCanOfferSeveralFreeStops() {
        let tour = Tour(id: "t", freePreviewStops: 2, title: LocalizedText(["en": "T"]), stops: [stop("a"), stop("b"), stop("c")])
        let policy = AccessPolicy(catalog: Catalog(tours: [tour]))
        #expect(policy.access(toStopId: "a", entitlements: .none) == .freePreview)
        #expect(policy.access(toStopId: "b", entitlements: .none) == .freePreview)
        #expect(policy.access(toStopId: "c", entitlements: .none) == .locked)
        #expect(policy.access(to: tour, entitlements: .none) == .preview)
    }

    @Test func olderCatalogsDefaultToOneFreeStopAndFeatureTheFreeTour() throws {
        let json = #"{"schemaVersion":1,"generatedAt":"","freeTourId":"t","languages":["en"],"tours":[{"id":"t","kind":"themed","title":{"en":"T"},"stops":[]}]}"#
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(json.utf8))
        #expect(catalog.tours[0].freePreviewStops == 1)
        #expect(catalog.featuredTourId == "t")
    }

    @Test func noFreeTourMeansEveryTourIsSold() {
        let catalog = Catalog(freeTourId: "", tours: [Tour(id: "a", title: LocalizedText(["en": "A"]), stops: []),
                                                     Tour(id: "b", title: LocalizedText(["en": "B"]), stops: [])])
        #expect(ProductCatalog.derived(from: catalog).tourProduct(forTourId: "a") != nil)
        #expect(catalog.featuredTourId == "a")
    }
}
