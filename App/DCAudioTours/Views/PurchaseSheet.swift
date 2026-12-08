import StoreKit
import SwiftUI
import TourKit

/// Where the legal pages live. The web app shows its terms and privacy policy inside the app (no separate
/// URLs yet), so both open the site root until it publishes dedicated pages.
enum LegalLinks {
    static let terms = URL(string: "https://dcaudiotours.com")!
    static let privacy = URL(string: "https://dcaudiotours.com")!
}

extension StoreIssue {
    var message: LocalizedStringKey {
        switch self {
        case .productsUnavailable: "Prices are unavailable right now. Check your connection and try again."
        case .purchaseFailed: "The purchase didn’t go through. Please try again."
        case .unverified: "The App Store couldn’t verify this purchase."
        case .restoreFailed: "Couldn’t restore purchases. Check your connection and try again."
        case .paymentsDisabled: "Purchases are turned off on this device."
        }
    }
}

extension StoreNotice {
    var message: LocalizedStringKey {
        switch self {
        case .purchased: "Thanks! Your purchase is unlocked."
        case .pending: "Your purchase is waiting for approval. It unlocks automatically once approved."
        case .restored: "Purchases restored."
        case .nothingToRestore: "No earlier purchases were found for this Apple Account."
        }
    }
}

/// Purchase options for a locked tour: this tour, the Starter bundle, and the all-access pass.
/// Presented from `RootView` via `AppModel.presentPurchase(for:)`, so every locked state can reach it.
struct PurchaseSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showWebRestore = false

    private var store: StoreService { model.store }
    private var tour: Tour? { model.purchaseTourId.flatMap { model.tour(id: $0) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    messages
                    options
                    restoreButton
                    disclosures
                }
                .padding(.horizontal, 22)
                .padding(.top, 24)
                .padding(.bottom, 32)
            }
            .background(Ed.bg.ignoresSafeArea())
            .navigationTitle("Unlock tours")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } }
            }
            .navigationDestination(isPresented: $showWebRestore) { RestoreWebPurchaseView() }
        }
        .tint(Ed.accent)
        .task { if !store.productsLoaded { await store.loadProducts() } }
        .onChange(of: store.notice) { _, notice in
            if notice == .purchased { dismiss() }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("One-time purchase")
            if let tour {
                Text(tour.title[model.language])
                    .font(EdFont.serif(30, relativeTo: .title))
                    .foregroundStyle(Ed.textStrong)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("The first stop of every tour is free. Buy once to hear every stop, with no subscription.")
                .font(.system(size: 15)).foregroundStyle(Ed.textMuted)
        }
    }

    // MARK: Messages

    @ViewBuilder private var messages: some View {
        if let issue = store.issue {
            Label(issue.message, systemImage: "exclamationmark.triangle")
                .font(.system(size: 14)).foregroundStyle(Ed.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
        } else if let notice = store.notice, notice != .purchased {
            Label(notice.message, systemImage: "checkmark.circle")
                .font(.system(size: 14)).foregroundStyle(Ed.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
        }
    }

    // MARK: Options

    private var hasOptions: Bool {
        store.starterProduct != nil || store.allAccessProduct != nil || tour.flatMap { store.tourProduct(for: $0.id) } != nil
    }

    @ViewBuilder private var options: some View {
        if store.isLoadingProducts && !hasOptions {
            HStack(spacing: 12) {
                ProgressView()
                Text("Loading prices…").font(.system(size: 15)).foregroundStyle(Ed.textMuted)
            }
            .frame(maxWidth: .infinity)
            .card(padding: 26)
        } else if !hasOptions {
            VStack(spacing: 14) {
                Text("Prices are unavailable right now. Check your connection and try again.")
                    .font(.system(size: 15)).foregroundStyle(Ed.textMuted).multilineTextAlignment(.center)
                Button("Try again") { Task { await store.loadProducts() } }
                    .buttonStyle(.ghost)
            }
            .frame(maxWidth: .infinity)
            .card(padding: 26)
        } else {
            VStack(spacing: 14) {
                if let tour, let product = store.tourProduct(for: tour.id) {
                    PurchaseOptionCard(
                        title: "This tour", detail: Text(verbatim: tour.title[model.language]),
                        product: product, owned: model.access(to: tour) == .owned, badge: nil, highlighted: false)
                }
                if let product = store.starterProduct {
                    PurchaseOptionCard(
                        title: "Starter bundle", detail: Text("Includes \(starterTourNames)"),
                        product: product, owned: store.owns(productId: product.id), badge: nil, highlighted: false)
                }
                if let product = store.allAccessProduct {
                    PurchaseOptionCard(
                        title: "All-access pass", detail: Text("Every paid tour, including tours added later."),
                        product: product, owned: store.owns(productId: product.id), badge: "Best value", highlighted: true)
                }
            }
        }
    }

    private var starterTourNames: String {
        let ids = store.productCatalog.bundleProducts.first?.tourIds ?? []
        let names = ids.compactMap { model.tour(id: $0)?.title[model.language] }
        return names.formatted(.list(type: .and, width: .standard))
    }

    // MARK: Restore + disclosures

    private var restoreButton: some View {
        VStack(spacing: 10) {
            restoreAction
            Button("Bought on the website? Restore with your email") { showWebRestore = true }
                .font(.system(size: 14, weight: .medium))
                .multilineTextAlignment(.center)
                .disabled(store.isBusy)
        }
        .frame(maxWidth: .infinity)
    }

    private var restoreAction: some View {
        Button {
            Task { await store.restore() }
        } label: {
            HStack(spacing: 10) {
                if store.isRestoring { ProgressView() }
                Text("Restore Purchases")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.ghost)
        .disabled(store.isBusy)
    }

    private var disclosures: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("These are one-time purchases, not subscriptions. You pay once and there are no recurring charges.")
            Text("Purchases are charged to your Apple Account and can be restored on any device signed in to it.")
            HStack(spacing: 18) {
                Link("Terms of Use", destination: LegalLinks.terms)
                Link("Privacy Policy", destination: LegalLinks.privacy)
            }
            .font(.system(size: 13, weight: .semibold))
        }
        .font(.system(size: 13))
        .foregroundStyle(Ed.textDim)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One purchasable option: title, short description, price from StoreKit, and a Buy button.
private struct PurchaseOptionCard: View {
    let title: LocalizedStringKey
    let detail: Text
    let product: Product
    let owned: Bool
    let badge: LocalizedStringKey?
    let highlighted: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if let badge {
                        Text(badge)
                            .textCase(.uppercase)
                            .font(.system(size: 10, weight: .bold)).tracking(0.8)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .foregroundStyle(Ed.onAccent)
                            .background(Ed.accent, in: Capsule())
                    }
                    Text(title)
                        .font(EdFont.serif(21, relativeTo: .headline))
                        .foregroundStyle(Ed.textStrong)
                }
                Spacer(minLength: 8)
                Text(verbatim: product.displayPrice)
                    .font(EdFont.serif(22, relativeTo: .title3))
                    .foregroundStyle(Ed.textStrong)
            }
            detail.font(.system(size: 14)).foregroundStyle(Ed.textMuted)

            if owned {
                Label("Owned", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Ed.success)
            } else {
                Button {
                    Task { await store.purchase(product) }
                } label: {
                    HStack(spacing: 10) {
                        if store.purchasingProductId == product.id { ProgressView() }
                        Text("Buy")
                    }
                }
                .buttonStyle(.editorial(fill: highlighted ? Ed.accent : Ed.textStrong,
                                        ink: highlighted ? Ed.onAccent : Ed.bg, fullWidth: true))
                .disabled(store.isBusy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 18)
        .overlay {
            if highlighted {
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).stroke(Ed.accent, lineWidth: 2)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
