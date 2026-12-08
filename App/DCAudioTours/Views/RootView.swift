import CoreSpotlight
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model

        TabView(selection: $model.selectedTab) {
            ToursView()
                .tabItem { Label("Tours", systemImage: "headphones") }
                .tag(AppTab.tours)
            NearbyView()
                .tabItem { Label("Nearby", systemImage: "location.viewfinder") }
                .tag(AppTab.nearby)
            SettingsView()
                .tabItem { Label("More", systemImage: "ellipsis") }
                .tag(AppTab.settings)
        }
        // Text("…") literals follow the language chosen in the app, not only the system language.
        .tint(Ed.accent)
        .environment(\.locale, Locale(identifier: model.language.localeIdentifier))
        .sheet(isPresented: $model.showFullPlayer) {
            FullPlayerView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $model.showPurchaseSheet) {
            PurchaseSheet()
                .presentationDragIndicator(.visible)
        }
        // Retry the token exchange (and pick up purchases made elsewhere) whenever the app comes forward.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.store.refresh() } }
        }
        // Tapping a tour in Spotlight search lands on that tour.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, id.hasPrefix("tour:") {
                model.open(tourId: String(id.dropFirst("tour:".count)))
            }
        }
        .onChange(of: model.audio.isPlaying) { _, playing in
            if !playing { model.savePlaybackPosition() }
        }
    }
}

extension View {
    /// Docks the mini player above the tab bar whenever something is playing.
    func miniPlayerInset() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { MiniPlayerBar() }
    }
}
