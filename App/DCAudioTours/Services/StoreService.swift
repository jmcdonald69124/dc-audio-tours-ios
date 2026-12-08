import Foundation
import Observation
import Security
import StoreKit
import TourKit

/// Something went wrong that the purchase sheet should tell the listener about (shown via localized keys).
enum StoreIssue: Equatable {
    case productsUnavailable
    case purchaseFailed
    case unverified
    case restoreFailed
    case paymentsDisabled
}

/// A non-error result worth telling the listener about.
enum StoreNotice: Equatable {
    case purchased
    case pending
    case restored
    case nothingToRestore
}

/// StoreKit 2 purchases for the paid tours.
///
/// What a listener owns comes from StoreKit locally (`Transaction.currentEntitlements`), so the UI
/// unlocks even when offline. The audio server additionally needs proof: the verified transactions are
/// sent to `POST /api/apple/verify`, which returns a token that goes on audio URLs as `?t=<token>`.
/// That exchange is retried on every launch, foreground and purchase until it succeeds.
@MainActor @Observable
final class StoreService {
    // MARK: Observable state
    /// Loaded StoreKit products, keyed by product id. Missing ids are unavailable (not configured in App Store Connect).
    private(set) var products: [String: Product] = [:]
    private(set) var ownedProductIds: Set<String> = []
    /// StoreKit-owned UNION web-owned (see `webTourIds`).
    private(set) var entitlements: Entitlements = .none
    /// Tours unlocked by a website (Stripe) purchase, proven by an emailed code. Not secret, persisted in
    /// UserDefaults, and never touched by StoreKit refreshes or revocations.
    private(set) var webTourIds: Set<String> = []
    private(set) var audioToken: String?
    private(set) var isLoadingProducts = false
    private(set) var productsLoaded = false
    private(set) var purchasingProductId: String?
    private(set) var isRestoring = false
    private(set) var issue: StoreIssue?
    private(set) var notice: StoreNotice?

    var isBusy: Bool { purchasingProductId != nil || isRestoring }

    // MARK: Configuration
    private(set) var productCatalog: ProductCatalog
    private var tourCatalog: Catalog?
    private let baseURL: URL
    private let restoreService: RestoreByEmailService

    /// What StoreKit alone grants (before merging the web-owned set).
    @ObservationIgnored private var storeKitEntitlements: Entitlements = .none
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var isExchanging = false
    @ObservationIgnored private var exchangeAgain = false
    @ObservationIgnored private var started = false
    /// JWS strings of the currently owned, verified transactions (what the server verifies).
    @ObservationIgnored private var ownedJWS: [String] = []
    /// True while the latest owned set has not been accepted by the server yet.
    @ObservationIgnored private var exchangePending = false

    init(baseURL: URL) {
        self.baseURL = baseURL
        restoreService = RestoreByEmailService(baseURL: baseURL)
        productCatalog = BundledContent.productCatalog() ?? ProductCatalog(products: [])
        audioToken = KeychainStore.read(account: Self.tokenAccount)
        webTourIds = Set(UserDefaults.standard.stringArray(forKey: Self.webTourIdsKey) ?? [])
    }

    // MARK: Lifecycle

    /// Call once the tour catalog is loaded.
    func start(catalog: Catalog) async {
        tourCatalog = catalog
        recomputeEntitlements()
        // No products.json in the bundle (or an empty one): derive ids from the tour catalog.
        if productCatalog.products.isEmpty { productCatalog = ProductCatalog.derived(from: catalog) }
        guard !started else { return }
        started = true
        listenForTransactions()
        await refresh()
        await loadProducts()
    }

    /// Foreground / launch refresh: rebuild what is owned and retry the token exchange if needed.
    func refresh() async {
        await rebuildOwned()
        await exchangeIfNeeded()
    }

    private func listenForTransactions() {
        updatesTask?.cancel()
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                await self.handleUpdate(result)
            }
        }
    }

    private func handleUpdate(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = result else { return }
        await transaction.finish()
        await refresh()
    }

    // MARK: Products

    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let loaded = try await Product.products(for: productCatalog.productIds)
            products = Dictionary(loaded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            productsLoaded = true
            if issue == .productsUnavailable { issue = nil }
        } catch {
            productsLoaded = false
            issue = .productsUnavailable
        }
    }

    func product(id: String?) -> Product? { id.flatMap { products[$0] } }

    func tourProduct(for tourId: String) -> Product? { product(id: productCatalog.tourProduct(forTourId: tourId)?.id) }
    var starterProduct: Product? { product(id: productCatalog.bundleProducts.first?.id) }
    var allAccessProduct: Product? { product(id: productCatalog.allAccessProduct?.id) }

    func owns(productId: String) -> Bool { ownedProductIds.contains(productId) }

    // MARK: Purchase

    func purchase(_ product: Product) async {
        guard purchasingProductId == nil else { return }
        issue = nil; notice = nil
        guard AppStore.canMakePayments else { issue = .paymentsDisabled; return }
        purchasingProductId = product.id
        defer { purchasingProductId = nil }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    await transaction.finish()
                    await refresh()
                    notice = .purchased
                case .unverified:
                    issue = .unverified
                }
            case .userCancelled:
                break
            case .pending:
                // Ask to Buy / SCA: the purchase arrives later through Transaction.updates.
                notice = .pending
            @unknown default:
                break
            }
        } catch {
            issue = .purchaseFailed
        }
    }

    /// "Restore Purchases": asks the App Store to sync, then rebuilds from the entitlements it returns.
    func restore() async {
        guard !isRestoring else { return }
        issue = nil; notice = nil
        isRestoring = true
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
            await refresh()
            let hasAny = entitlements.allAccess || !entitlements.tourIds.isEmpty
            notice = hasAny ? .restored : .nothingToRestore
        } catch {
            // Includes the user cancelling the App Store sign-in prompt.
            await refresh()
            issue = .restoreFailed
        }
    }

    func dismissMessages() { issue = nil; notice = nil }

    // MARK: Owned set

    private func rebuildOwned() async {
        var ids = Set<String>()
        var jws: [String] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            if transaction.revocationDate != nil { continue }
            if let expiry = transaction.expirationDate, expiry < Date() { continue }
            ids.insert(transaction.productID)
            jws.append(result.jwsRepresentation)
        }
        if ids != ownedProductIds || Set(jws) != Set(ownedJWS) { exchangePending = true }
        ownedProductIds = ids
        ownedJWS = jws
        if let tourCatalog {
            storeKitEntitlements = productCatalog.entitlements(owning: ids, catalog: tourCatalog)
            recomputeEntitlements()
        }
        // Refunded / revoked every Apple purchase: forget the token too, unless the listener still owns
        // website purchases (the token is what proves those to the audio server).
        if ids.isEmpty, webTourIds.isEmpty, audioToken != nil {
            audioToken = nil
            KeychainStore.delete(account: Self.tokenAccount)
        }
    }

    /// entitlements = StoreKit-owned UNION web-owned. Web ids that are not in the tour catalog are ignored.
    private func recomputeEntitlements() {
        guard let tourCatalog else { return }
        let web = Entitlements.web(tourIds: webTourIds, knownTourIds: Set(tourCatalog.tours.map(\.id)))
        entitlements = storeKitEntitlements.merged(with: web)
    }

    // MARK: Restore from a website purchase

    private static let webTourIdsKey = "store.webTourIds.v1"

    /// Emails a 6-digit code to the address (the server does not say whether purchases exist for it).
    func requestRestoreCode(email: String, language: TourLanguage?) async throws {
        try await restoreService.requestCode(email: email, language: language)
    }

    /// Checks the code. On success: stores the returned token (which already includes the token we sent,
    /// i.e. any Apple unlocks), adds the returned tours to the persisted web-owned set and returns them.
    @discardableResult
    func confirmRestore(email: String, code: String) async throws -> [String] {
        let result = try await restoreService.confirm(email: email, code: code, token: audioToken)
        audioToken = result.token
        KeychainStore.write(result.token, account: Self.tokenAccount)
        webTourIds.formUnion(result.tourIds)
        UserDefaults.standard.set(webTourIds.sorted(), forKey: Self.webTourIdsKey)
        recomputeEntitlements()
        return result.tourIds
    }

    // MARK: Token exchange

    private static let tokenAccount = "audio-token"

    /// Sends the verified transactions to the server and stores the token it returns. Offline or a server
    /// error is not fatal: entitlements still come from StoreKit, and this runs again on the next
    /// launch, foreground or purchase.
    private func exchangeIfNeeded() async {
        guard !ownedJWS.isEmpty, exchangePending || audioToken == nil else { return }
        if isExchanging { exchangeAgain = true; return }
        isExchanging = true
        defer { isExchanging = false }
        repeat {
            exchangeAgain = false
            let jws = ownedJWS
            if let token = await postVerify(transactions: jws, token: audioToken) {
                if token != audioToken {
                    audioToken = token
                    KeychainStore.write(token, account: Self.tokenAccount)
                }
                if jws == ownedJWS { exchangePending = false }
            }
        } while exchangeAgain
    }

    private struct VerifyResponse: Decodable { let token: String }

    private func postVerify(transactions: [String], token: String?) async -> String? {
        var body: [String: Any] = ["transactions": transactions]
        if let token, !token.isEmpty { body["token"] = token }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        var request = URLRequest(url: baseURL.appendingPathComponent("api/apple/verify"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        request.timeoutInterval = 20

        do {
            let (responseData, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(VerifyResponse.self, from: responseData)
            return decoded.token.isEmpty ? nil : decoded.token
        } catch {
            return nil
        }
    }
}

// MARK: - Keychain

/// Minimal generic-password Keychain wrapper. `AfterFirstUnlock` so narration can keep loading with the screen locked.
enum KeychainStore {
    private static let service = "com.fettink.dcaudiotours"

    private static func query(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read(account: String) -> String? {
        var q = query(account: account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, account: String) {
        let data = Data(value.utf8)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query(account: account) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(account: account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func delete(account: String) {
        SecItemDelete(query(account: account) as CFDictionary)
    }
}
