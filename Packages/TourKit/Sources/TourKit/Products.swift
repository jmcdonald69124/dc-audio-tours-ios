import Foundation

public enum ProductKind: String, Codable, Sendable {
    /// One tour.
    case tour
    /// A fixed set of tours (the Starter bundle).
    case bundle
    /// The all-access pass.
    case all
}

/// One purchasable product, as listed in the bundled `products.json`.
public struct ProductEntry: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let kind: ProductKind
    /// Tours this product unlocks. Empty for `.all` (it unlocks everything).
    public let tourIds: [String]
    public let usdCents: Int

    public init(id: String, kind: ProductKind, tourIds: [String] = [], usdCents: Int = 0) {
        self.id = id; self.kind = kind; self.tourIds = tourIds; self.usdCents = usdCents
    }
}

/// The App Store products and what each one unlocks. The bundled file is written by the web
/// repo's export script: `{"bundleId":"…","products":[{"id","kind","tourIds","usdCents"}]}`.
/// The server's `/api/apple/verify` uses the same mapping, so the app and the audio server agree.
public struct ProductCatalog: Sendable, Equatable {
    public static let defaultBundleId = "com.fettink.dcaudiotours"
    public static let starterTourIds = ["oddities", "food-markets"]

    public let bundleId: String
    public let products: [ProductEntry]

    public init(bundleId: String = ProductCatalog.defaultBundleId, products: [ProductEntry]) {
        self.bundleId = bundleId; self.products = products
    }

    // MARK: Decoding

    private struct Raw: Decodable {
        var bundleId: String?
        var products: [Lossy]?
    }

    /// Decodes one array element; a malformed or unknown-kind entry becomes `nil` instead of failing the file.
    private struct Lossy: Decodable {
        let entry: ProductEntry?
        init(from decoder: Decoder) throws {
            entry = try? ProductEntry(from: decoder)
        }
    }

    /// Defensive decode: bad entries are dropped, a missing bundle id falls back to the default.
    /// Throws only if the data is not JSON of the expected top-level shape.
    public static func decode(from data: Data) throws -> ProductCatalog {
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        var seen = Set<String>()
        let entries = (raw.products ?? []).compactMap(\.entry).filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        return ProductCatalog(bundleId: raw.bundleId ?? defaultBundleId, products: entries)
    }

    // MARK: Derivation (fallback when products.json is missing)

    /// `<bundleId>.tour.<tourId with '-' replaced by '_'>`
    public static func tourProductId(bundleId: String = defaultBundleId, tourId: String) -> String {
        "\(bundleId).tour.\(tourId.replacingOccurrences(of: "-", with: "_"))"
    }

    public static func allProductId(bundleId: String = defaultBundleId) -> String { "\(bundleId).all" }
    public static func starterProductId(bundleId: String = defaultBundleId) -> String { "\(bundleId).starter" }

    /// Builds the product list from the tour catalog: all-access, Starter, and one product per paid tour.
    public static func derived(from catalog: Catalog, bundleId: String = defaultBundleId) -> ProductCatalog {
        var entries = [
            ProductEntry(id: allProductId(bundleId: bundleId), kind: .all, usdCents: 1999),
            ProductEntry(id: starterProductId(bundleId: bundleId), kind: .bundle, tourIds: starterTourIds, usdCents: 699),
        ]
        for tour in catalog.tours where !tour.isFree && (catalog.freeTourId.isEmpty || tour.id != catalog.freeTourId) {
            entries.append(ProductEntry(id: tourProductId(bundleId: bundleId, tourId: tour.id), kind: .tour, tourIds: [tour.id], usdCents: 399))
        }
        return ProductCatalog(bundleId: bundleId, products: entries)
    }

    // MARK: Lookups

    public var productIds: [String] { products.map(\.id) }

    public func entry(id: String) -> ProductEntry? { products.first { $0.id == id } }

    /// Tours unlocked by a product id (empty for `.all` and for unknown ids).
    public func tourIds(forProductId id: String) -> [String] { entry(id: id)?.tourIds ?? [] }

    public var allAccessProduct: ProductEntry? { products.first { $0.kind == .all } }
    public var bundleProducts: [ProductEntry] { products.filter { $0.kind == .bundle } }

    /// The single-tour product for a tour, if one exists.
    public func tourProduct(forTourId tourId: String) -> ProductEntry? {
        products.first { $0.kind == .tour && $0.tourIds == [tourId] }
    }

    /// Bundles that include the tour.
    public func bundleProducts(containing tourId: String) -> [ProductEntry] {
        bundleProducts.filter { $0.tourIds.contains(tourId) }
    }

    // MARK: Entitlements

    /// Turns the product ids a listener owns into what they may play. Unknown product ids and tour
    /// ids that are not in the catalog are ignored; ownership accumulates across products.
    public func entitlements(owning owned: Set<String>, catalog: Catalog) -> Entitlements {
        let known = Set(catalog.tours.map(\.id))
        var result = Entitlements.none
        for id in owned {
            guard let entry = entry(id: id) else { continue }
            switch entry.kind {
            case .all:
                result.allAccess = true
            case .tour, .bundle:
                result.tourIds.formUnion(entry.tourIds.filter { known.contains($0) })
            }
        }
        return result
    }
}
